import Foundation
@testable import JaxBufferApp
import XCTest

final class SharedAssetLayoutAndExportTests: XCTestCase {
  private let files = FileManager.default
  private let package = AssetRootLocator.sourcePackageRoot
  private let override = "JAX_BUFFER_ASSETS_DIR"

  private func temporaryDirectory() throws -> URL {
    let url = files.temporaryDirectory.appendingPathComponent("JaxAssets-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: url) }
    return url.resolvingSymlinksInPath()
  }

  private func write(_ string: String, to url: URL) throws {
    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(string.utf8).write(to: url, options: .atomic)
  }

  private func packageFixture(_ url: URL, internalLayout: Bool) throws {
    for name in ["Package.swift", "Packages/PetCore/Package.swift", "Sources/JaxBufferApp/JaxBufferMain.swift"] {
      try write("// fixture", to: url.appendingPathComponent(name))
    }
    if internalLayout {
      try write("#!/bin/sh", to: url.appendingPathComponent("scripts/export_public_repo.sh"))
    }
  }

  private func locate(_ package: URL, environment: [String: String] = [:]) throws -> AssetRootLocator {
    try AssetRootLocator.locate(bundleURL: package.appendingPathComponent("bin"), resourceURL: nil,
                                packageRoot: package, environment: environment)
  }

  func testAppIgnoresOverrideSourceAndBuildAndRejectsRedirects() throws {
    let temp = try temporaryDirectory()
    let valid = try AssetRootLocator.current.get()
    let app = temp.appendingPathComponent("Jax Buffer.app", isDirectory: true)
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    let assets = resources.appendingPathComponent("assets", isDirectory: true)
    try files.createDirectory(at: resources, withIntermediateDirectories: true)
    try files.copyItem(at: valid.root, to: temp.appendingPathComponent("assets"))
    func packaged(_ resourceURL: URL?, _ path: String) throws -> AssetRootLocator {
      try AssetRootLocator.locate(bundleURL: app, resourceURL: resourceURL, packageRoot: package,
                                  environment: [override: path])
    }
    XCTAssertThrowsError(try packaged(nil, valid.root.path))
    XCTAssertThrowsError(try packaged(resources, valid.root.path))
    XCTAssertThrowsError(try packaged(temp, valid.root.path))
    try files.createSymbolicLink(at: assets, withDestinationURL: valid.root)
    XCTAssertThrowsError(try packaged(resources, valid.root.path))
    try files.removeItem(at: assets)
    try files.copyItem(at: valid.root, to: assets)
    let loaded = try packaged(resources, "/missing")
    XCTAssertEqual(loaded.root.path, assets.path)
    XCTAssertEqual(loaded.brand, loaded.menuBar)
    XCTAssertEqual(loaded.appIcon.lastPathComponent, "AppIcon.icns")
    let plugin = loaded.plugins.appendingPathComponent("mini_game")
    try files.removeItem(at: plugin)
    XCTAssertThrowsError(try packaged(resources, valid.root.path))
    try files.createSymbolicLink(at: plugin, withDestinationURL: valid.plugins.appendingPathComponent("mini_game"))
    XCTAssertThrowsError(try packaged(resources, valid.root.path))
  }

  func testExactInternalAndPublicLayoutsNeverSearchAncestors() throws {
    let temp = try temporaryDirectory()
    let valid = try AssetRootLocator.current.get()
    let project = temp.appendingPathComponent("workspace/project")
    let internalPackage = project.appendingPathComponent("apps/jax_buffer")
    let internalRoot = project.appendingPathComponent("assets")
    try packageFixture(internalPackage, internalLayout: true)
    // Even a *complete* sibling or ancestor is not a valid fallback.
    try files.copyItem(at: valid.root, to: temp.appendingPathComponent("assets"))
    try write("{}", to: internalPackage.appendingPathComponent("assets/runtime_assets_manifest.json"))
    XCTAssertThrowsError(try locate(internalPackage))
    try files.copyItem(at: valid.root, to: internalRoot)
    XCTAssertEqual(try locate(internalPackage).root.path, internalRoot.path)
    let externalPackage = project.appendingPathComponent("nested/public")
    let publicRoot = externalPackage.appendingPathComponent("assets")
    try packageFixture(externalPackage, internalLayout: false)
    XCTAssertThrowsError(try locate(externalPackage))
    try files.copyItem(at: valid.root, to: publicRoot)
    XCTAssertEqual(try locate(externalPackage).root.path, publicRoot.path)
    try write("{}", to: publicRoot.appendingPathComponent("runtime_assets_manifest.json"))
    XCTAssertThrowsError(try locate(externalPackage))
    try files.removeItem(at: internalPackage.appendingPathComponent("Package.swift"))
    XCTAssertThrowsError(try locate(internalPackage))
  }

  func testExplicitOverrideWinsOrFailsWithoutFallback() throws {
    let temp = try temporaryDirectory()
    let root = temp.appendingPathComponent("custom")
    try files.copyItem(at: AssetRootLocator.current.get().root, to: root)
    XCTAssertEqual(try locate(package, environment: [override: root.path]).root.path, root.path)
    for invalid in ["", " ", temp.path, root.appendingPathComponent("absent").path] {
      XCTAssertThrowsError(try locate(package, environment: [override: invalid])) { error in
        XCTAssertTrue(error.localizedDescription.contains(self.override))
      }
    }
    try write("broken", to: root.appendingPathComponent("packs/builtin/default_naiwa/images/clips/performances/mvp.webp"))
    XCTAssertThrowsError(try locate(package, environment: [override: root.path]))
    try write("{}", to: root.appendingPathComponent("runtime_assets_manifest.json"))
    XCTAssertThrowsError(try locate(package, environment: [override: root.path]))
  }

  func testNoSwiftPMResourceAccessorOrCopies() throws {
    XCTAssertFalse(files.fileExists(atPath: package.appendingPathComponent("Sources/JaxBufferApp/Resources").path))
    let packageSource = try String(contentsOf: package.appendingPathComponent("Package.swift"), encoding: .utf8)
    XCTAssertFalse(packageSource.contains(".copy("))
    let accessor = ["Bundle", "module"].joined(separator: ".")
    for subtree in ["Sources", "Tests", "Packages/PetCore/Sources", "Packages/PetCore/Tests"] {
      let root = package.appendingPathComponent(subtree)
      let paths = try files.subpathsOfDirectory(atPath: root.path)
      for path in paths where path.hasSuffix(".swift") {
        let code = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        XCTAssertFalse(code.contains(accessor), path)
      }
    }
  }

  @discardableResult
  private func run(_ args: [String], in directory: URL, succeeds: Bool = true, environment: [String: String] = [:],
                   file: StaticString = #filePath, line: UInt = #line) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.currentDirectoryURL = directory
    process.arguments = args
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus == 0, succeeds, "\(args): \(output)", file: file, line: line)
    return output
  }

  func testCheckerRejectsMalformedSchemaMissingPluginAndNonIndependentFrame() throws {
    let temp = try temporaryDirectory()
    let valid = try AssetRootLocator.current.get()
    let root = temp.appendingPathComponent("assets")
    try files.copyItem(at: valid.root, to: root)
    let check = ["python3", package.appendingPathComponent("scripts/check_runtime_assets.py").path,
                 "--assets-dir", root.path]
    try run(check, in: temp)
    let schema = root.appendingPathComponent("schemas/runtime_assets_manifest.schema.json")
    let original = try Data(contentsOf: schema)
    try write("{}", to: schema)
    XCTAssertTrue(try run(check, in: temp, succeeds: false).contains("schema"))
    try original.write(to: schema)
    let audio = root.appendingPathComponent("packs/builtin/default_naiwa/audio/dances/mvp.m4a")
    let originalAudio = try Data(contentsOf: audio)
    var wrongCodec = originalAudio
    let codec = try XCTUnwrap(wrongCodec.range(of: Data("alac".utf8)))
    wrongCodec.replaceSubrange(codec, with: Data("mp4a".utf8))
    try wrongCodec.write(to: audio)
    XCTAssertTrue(try run(check, in: temp, succeeds: false).contains("stereo ALAC"))
    try originalAudio.write(to: audio)
    let movie = root.appendingPathComponent("packs/builtin/default_naiwa/images/clips/performances/mvp.webp")
    var bytes = try Data(contentsOf: movie)
    let frame = try XCTUnwrap(bytes.range(of: Data("ANMF".utf8)))
    let flags = frame.lowerBound + 8 + 15
    bytes[flags] = 0
    try bytes.write(to: movie)
    XCTAssertTrue(try run(check, in: temp, succeeds: false).contains("independent"))
    try files.removeItem(at: root.appendingPathComponent("packs/plugins/wellness_reminder"))
    XCTAssertTrue(try run(check, in: temp, succeeds: false).contains("wellness_reminder"))
  }

  func testExplicitSigningNeverFallsBackToAdHoc() throws {
    let temp = try temporaryDirectory()
    let bin = temp.appendingPathComponent("bin")
    func tool(_ name: String, _ body: String) throws {
      let script = bin.appendingPathComponent(name)
      try write("#!/bin/sh\n" + body + "\n", to: script)
      try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }
    try tool("security", "echo '1) 0123456789 \"Fixture Certificate\"'")
    try tool("swift", #"echo "$(dirname "$0")""#)
    try tool("JaxBufferApp", "exit 0")
    try tool("codesign", #"echo "attempt: $*" >&2; exit 1"#)
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    var env = ["SIGN_IDENTITY": "Absent", "PATH": bin.path + ":" + path,
               "JAX_BUFFER_BUILD_DIR": temp.appendingPathComponent("build").path]
    let args = [package.appendingPathComponent("scripts/run_dev_macos.sh").path, "--build-only"]
    let missing = try run(args, in: temp, succeeds: false, environment: env)
    XCTAssertTrue(missing.contains("SIGN_IDENTITY not found"), missing)
    XCTAssertFalse(missing.contains("attempt:"))
    env["SIGN_IDENTITY"] = "Fixture Certificate"
    let failed = try run(args, in: temp, succeeds: false, environment: env)
    XCTAssertTrue(failed.contains("--sign Fixture Certificate"), failed)
    XCTAssertTrue(failed.contains("Signing failed"), failed)
    XCTAssertFalse(failed.contains("--sign -"), failed)
  }

  func testDryRunPreservesPublishedImageAndChecksumsEvenWithExplicitReleaseDirectory() throws {
    let temp = try temporaryDirectory()
    let scripts = temp.appendingPathComponent("scripts")
    let release = temp.appendingPathComponent("build/release/v2.1.0")
    let dmg = "JaxBuffer-v2.1.0-macos-universal.dmg"
    let bin = temp.appendingPathComponent("bin")
    func tool(_ url: URL, _ script: String) throws {
      try write("#!/bin/sh\n" + script + "\n", to: url)
      try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    try write("signed", to: release.appendingPathComponent(dmg))
    try write("published", to: release.appendingPathComponent("SHA256SUMS.txt"))
    try write("", to: scripts.appendingPathComponent("Release.entitlements"))
    try write("", to: scripts.appendingPathComponent("check_runtime_assets.py"))
    let script = scripts.appendingPathComponent("release_macos.sh")
    try files.copyItem(at: package.appendingPathComponent("scripts/release_macos.sh"), to: script)
    // Exercise the real bundle, image and checksum paths using tiny tool fixtures.
    try tool(scripts.appendingPathComponent("stage_macos_assets.sh"), #"""
      mkdir -p "$1/assets"
      touch "$1/assets/runtime_assets_manifest.json" "$1/AppIcon.icns"
      """#)
    try tool(bin.appendingPathComponent("swift"), #"""
      case "$*" in *x86_64*) echo "$PWD/bin/intel";; *) echo "$PWD/bin/arm";; esac
      """#)
    for arch in ["arm", "intel"] {
      try tool(bin.appendingPathComponent(arch + "/JaxBufferApp"), "# --validate-runtime-assets\nexit 0")
    }
    try tool(bin.appendingPathComponent("lipo"), #"""
      if [ "$1" = -create ]; then cp "$2" "$5"; exit; fi
      case "$2" in */intel/*) echo x86_64;; */arm/*) echo arm64;; *) echo 'arm64 x86_64';; esac
      """#)
    try tool(bin.appendingPathComponent("codesign"), "exit 0")
    try tool(bin.appendingPathComponent("hdiutil"), #"""
      if [ "$1" = verify ]; then test -f "$2" && test -z "$FAIL_VERIFY"; exit; fi
      while [ "$1" != -o ]; do shift; done
      echo 'dry run' > "$2"
      """#)
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    for explicit in [false, true] {
      let args = ["bash", script.path, "--dry-run", "--skip-build"] + (explicit ? ["--out-dir", release.path] : [])
      let parent = explicit ? release : temp.appendingPathComponent("build/release-dry-run")
      for fail in [false, true] {
        try run(args, in: temp, succeeds: !fail, environment: [
          "PATH": bin.path + ":" + path, "FAIL_VERIFY": fail ? "yes" : ""
        ])
        XCTAssertEqual(try String(contentsOf: release.appendingPathComponent(dmg), encoding: .utf8), "signed")
        XCTAssertEqual(try String(contentsOf: release.appendingPathComponent("SHA256SUMS.txt"), encoding: .utf8), "published")
        if !fail {
          let output = try XCTUnwrap(files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("v2.1.0-dry-run.") })
          try run(["shasum", "-a", "256", "-c", "SHA256SUMS.txt"], in: output)
          XCTAssertEqual(try String(contentsOf: output.appendingPathComponent(dmg), encoding: .utf8), "dry run\n")
        }
      }
    }
  }

  private func verifyPublicTree(_ root: URL) throws {
    for name in ["Package.swift", "Sources", "Tests", "Packages/PetCore", "assets", ".gitattributes", "scripts/stage_macos_assets.sh"] {
      XCTAssertTrue(files.fileExists(atPath: root.appendingPathComponent(name).path), name)
    }
    for name in ["scripts/export_public_repo.sh", "scripts/export_public_repo.py", "scripts/compile_pet_pack.py",
                 "scripts/compile_stage2_pack.py", "apps", "docs", ".local"] {
      XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent(name).path), name)
    }
    // macOS exposes the same temporary directory through /tmp and /private/tmp.
    let expected = root.resolvingSymlinksInPath().appendingPathComponent("assets", isDirectory: true)
    XCTAssertEqual(try locate(root).root.path, expected.path)
    try run(["python3", "scripts/check_runtime_assets.py"], in: root)
  }

  func testR220ExportProtectionAndIsolatedPublicLayout() throws {
    let exporter = package.appendingPathComponent("scripts/export_public_repo.sh")
    guard files.isExecutableFile(atPath: exporter.path) else {
      // Public checkouts ship only build tools. Exercise their own asset root.
      try verifyPublicTree(package)
      return
    }
    let temp = try temporaryDirectory()
    let checkout = temp.appendingPathComponent("clean checkout")
    try files.createDirectory(at: checkout, withIntermediateDirectories: true)
    try run(["git", "init", "-q"], in: checkout)
    let tracked = checkout.appendingPathComponent("original")
    try write("baseline", to: tracked)
    try run(["git", "add", "original"], in: checkout)
    try run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
             "-c", "commit.gpgsign=false", "commit", "-qm", "fixture"], in: checkout)
    let update = [exporter.path, "--target", checkout.path]
    let head = try run(["git", "rev-parse", "HEAD"], in: checkout)
    for flag in ["assume-unchanged", "skip-worktree"] {
      try run(["git", "update-index", "--" + flag, "original"], in: checkout)
      try write("hidden edit", to: tracked)
      XCTAssertTrue(try run(["git", "status", "--porcelain"], in: checkout).isEmpty)
      XCTAssertTrue(try run(update, in: temp, succeeds: false).contains("unsafe target index"))
      XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "hidden edit")
      XCTAssertEqual(try run(["git", "rev-parse", "HEAD"], in: checkout), head)
      try run(["git", "update-index", "--no-" + flag, "original"], in: checkout)
      try write("baseline", to: tracked)
    }
    try write("changed", to: tracked)
    XCTAssertTrue(try run(update, in: temp, succeeds: false).contains("dirty target"))
    XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "changed")
    try run(["git", "add", "original"], in: checkout)
    XCTAssertTrue(try run(update, in: temp, succeeds: false).contains("dirty target"))
    try run(["git", "restore", "--staged", "original"], in: checkout)
    try write("baseline", to: tracked)
    let untracked = checkout.appendingPathComponent("untracked")
    try write("keep me", to: untracked)
    XCTAssertTrue(try run(update, in: temp, succeeds: false).contains("dirty target"))
    XCTAssertEqual(try String(contentsOf: untracked, encoding: .utf8), "keep me")
    try files.removeItem(at: untracked)
    let project = package.deletingLastPathComponent().deletingLastPathComponent()
    let link = temp.appendingPathComponent("source-link")
    try files.createSymbolicLink(at: link, withDestinationURL: project)
    for path in [package, project, project.deletingLastPathComponent(), link.appendingPathComponent("nested")] {
      let error = try run([exporter.path, "--out-dir", path.path], in: temp, succeeds: false)
      XCTAssertTrue(error.contains("overlap"), error)
    }

    // Fail the staged build after validation. The original checkout must never move.
    let bin = temp.appendingPathComponent("bin")
    let stub = bin.appendingPathComponent("swift")
    try write("#!/bin/sh\necho staged-build-failed >&2\nexit 73\n", to: stub)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    let failed = try run(update, in: temp, succeeds: false, environment: ["PATH": bin.path + ":" + path])
    XCTAssertTrue(failed.contains("staged-build-failed"), failed)
    XCTAssertEqual(try run(["git", "rev-parse", "HEAD"], in: checkout), head)
    XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "baseline")
    try verifyInterruptedSwitch(in: temp, target: checkout)
    XCTAssertEqual(try run(["git", "rev-parse", "HEAD"], in: checkout), head)
    XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "baseline")
    XCTAssertTrue(try run(["git", "status", "--porcelain"], in: checkout).isEmpty)

    let output = temp.appendingPathComponent("isolated/public")
    try write("{}", to: temp.appendingPathComponent("assets/runtime_assets_manifest.json"))
    try run([exporter.path, "--out-dir", output.path], in: temp)
    try verifyPublicTree(output)
    XCTAssertFalse(files.fileExists(atPath: output.appendingPathComponent(".build").path))
    XCTAssertFalse(try files.contentsOfDirectory(atPath: temp.path).contains { $0.contains(".export-") })
  }

  private func verifyInterruptedSwitch(in directory: URL, target: URL) throws {
    // Deliver a real signal immediately after the atomic swap, without a
    // production-only failure switch or a race against a timer.
    let code = """
    import os, signal, sys
    from pathlib import Path
    sys.path.insert(0, sys.argv[1])
    import export_public_repo as exporter
    target = Path(sys.argv[2])
    stage = Path.cwd() / 'staged'
    stage.mkdir()
    (stage / 'new').write_text('replacement')
    previous = exporter.inspect_target(target, False)
    rename = exporter.rename
    def interrupted(source, dest, *, swap):
        rename(source, dest, swap=swap)
        exporter.rename = rename
        os.kill(os.getpid(), signal.SIGTERM)
    exporter.rename = interrupted
    signal.signal(signal.SIGTERM, exporter.interrupt)
    try:
        exporter.publish(stage, target, previous)
    except InterruptedError:
        assert exporter.inspect_target(target, False) == previous and (stage / 'new').exists()
    else:
        raise AssertionError('signal did not interrupt publication')
    """
    try run(["python3", "-B", "-c", code, package.appendingPathComponent("scripts").path, target.path], in: directory)
  }
}
