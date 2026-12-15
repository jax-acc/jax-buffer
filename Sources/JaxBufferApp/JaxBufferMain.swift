import Cocoa
import PetCore

@main
struct JaxBufferMain {
  @MainActor
  static func main() {
    // Headless CLI pack validator using the REAL PetCore PackRegistry + ManifestValidator (0 GUI flash!)
    if let idx = CommandLine.arguments.firstIndex(of: "--validate-pack"),
       idx + 1 < CommandLine.arguments.count {
      let packPath = CommandLine.arguments[idx + 1]
      let packURL = URL(fileURLWithPath: packPath, isDirectory: true)
      let registry = PackRegistry()
      registry.registerPackDirectory(packURL, layer: .userOverride)
      let errors = registry.validationIssues.filter { $0.severity == .error }
      let warnings = registry.validationIssues.filter { $0.severity == .warning }
      for w in warnings {
        print("[PACK-VALIDATE][WARN] \(w.code): \(w.message)")
      }
      for e in errors {
        print("[PACK-VALIDATE][ERROR] \(e.code): \(e.message)")
      }
      if !errors.isEmpty {
        print("[PACK-VALIDATE] FAIL errors=\(errors.count) warnings=\(warnings.count)")
        exit(1)
      }
      if registry.forms.isEmpty && registry.themes.isEmpty && registry.audioFiles.isEmpty && registry.dialogueCatalog.isEmpty {
        print("[PACK-VALIDATE][ERROR] empty_pack: No forms, themes, dialogue, or audio loaded from \(packPath)")
        exit(1)
      }
      print("[PACK-VALIDATE] PASS forms=\(registry.forms.count) themes=\(registry.themes.count) dialogue=\(registry.dialogueCatalog.count) audio=\(registry.audioFiles.count)")
      exit(0)
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
      app.run()
    }
  }
}
