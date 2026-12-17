import WidgetKit
import Foundation

// bridge12 diagnostic shim.
// bridge11 log proof: one coalesced reload was sent in background
// (reload sent via=swift-shim) but no provider load followed until the
// user tapped the widget (intent reload inside the extension works).
// Code check: kind "CodaPlayerWidget" matches the widget, WidgetKit is
// linked into the bridge dylib, and the call happens on the main queue.
// Remaining suspects: (a) the app process identity does not own the
// widget (signer rewrote the main bundle id, widget id kept the old
// prefix) so WidgetCenter finds no configurations and reload is a
// no-op; (b) WidgetKit budget/deferral in background.
// getCurrentConfigurations + bundle id in the log separate the two:
// configs empty => identity mismatch; configs present but no provider
// after FIRE => system deferral/budget.


// Other-certificate fix: discover App Group from the embedded
// provisioning profile (host app bundle; appex reads the same
// host profile). Prefer hardcoded owner group when entitled,
// else first entitled group.*, else fallback. (SecTask APIs are
// macOS-only in the SDK.)
func resolvedGroupID(_ fallback:String)->String{
 let bundle=Bundle.main.bundleURL
 let candidates=[bundle.appendingPathComponent("embedded.mobileprovision"),
                 bundle.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("embedded.mobileprovision")]
 for url in candidates{
  guard let raw=try? Data(contentsOf:url),
        let start=raw.range(of:Data("<?xml".utf8)),
        let end=raw.range(of:Data("</plist>".utf8),options:.backwards) else{ continue }
  let plist=raw.subdata(in:start.lowerBound..<end.upperBound)
  guard let root=try? PropertyListSerialization.propertyList(from:plist,options:[],format:nil) as? [String:Any],
        let ent=root["Entitlements"] as? [String:Any],
        let groups=ent["com.apple.security.application-groups"] as? [String],!groups.isEmpty else{ continue }
  if groups.contains(fallback){ return fallback }
  return groups.first(where:{$0.hasPrefix("group.")}) ?? fallback
 }
 return fallback
}
private let cwbGroupID = resolvedGroupID("group.a4cb01159be1f588.1")
private let cwbKind = "CodaPlayerWidget"

private func cwbLog(_ msg: String) {
    guard UserDefaults(suiteName: cwbGroupID)?.bool(forKey: "widgetLogEnabled") == true else { return }
    guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: cwbGroupID) else { return }
    let line = "\(Date().timeIntervalSince1970) shim \(msg)\n"
    let url = dir.appendingPathComponent("bridge-log.txt")
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}

@_cdecl("CWBLogWidgetConfigs")
public func CWBLogWidgetConfigs() {
    let bundle = Bundle.main.bundleIdentifier ?? "?"
    cwbLog("configs query bundle=\(bundle) mainThread=\(Thread.isMainThread)")
    WidgetCenter.shared.getCurrentConfigurations { result in
        switch result {
        case .success(let configs):
            let desc = configs.map { "\($0.kind)/\($0.family)" }.joined(separator: ",")
            cwbLog("configs result count=\(configs.count) [\(desc)] bundle=\(bundle)")
        case .failure(let error):
            cwbLog("configs error \(error) bundle=\(bundle)")
        }
    }
}

@_cdecl("CWBReloadWidgetTimelines")
public func CWBReloadWidgetTimelines() {
    let bundle = Bundle.main.bundleIdentifier ?? "?"
    cwbLog("reload begin bundle=\(bundle) kind=\(cwbKind) mainThread=\(Thread.isMainThread)")
    WidgetCenter.shared.getCurrentConfigurations { result in
        switch result {
        case .success(let configs):
            let desc = configs.map { "\($0.kind)/\($0.family)" }.joined(separator: ",")
            let hasKind = configs.contains { $0.kind == cwbKind }
            cwbLog("reload configs count=\(configs.count) [\(desc)] hasKind=\(hasKind) bundle=\(bundle)")
            // One reload only: bridge11 called reloadTimelines(ofKind:)
            // AND reloadAllTimelines() back to back, double-spending
            // whatever budget/deferral accounting the system applies.
            if hasKind {
                WidgetCenter.shared.reloadTimelines(ofKind: cwbKind)
                cwbLog("reload called mode=kind kind=\(cwbKind)")
            } else {
                WidgetCenter.shared.reloadAllTimelines()
                cwbLog("reload called mode=all (kind not in configs)")
            }
        case .failure(let error):
            cwbLog("reload configs error \(error) bundle=\(bundle); calling reloadAllTimelines")
            WidgetCenter.shared.reloadAllTimelines()
            cwbLog("reload called mode=all (configs error)")
        }
    }
}
