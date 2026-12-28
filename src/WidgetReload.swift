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
// SideStore/AltStore: ALTAppGroups in Info.plist is the actual
// provisioned group and wins over the provisioning profile.
// v2.7 test: manual group choice marker in every entitled
// group's defaults; newest marker naming an entitled group
// wins, else formal default resolution. v2.7 test4: the newest
// marker being "auto" (还原) also means the formal default,
// overriding any older manual marker. v2.7 test5: marker keys
// carry the host app's bundle id (widgetGroupChoice.<bundleID>)
// so two installed Codas authorised for the same groups keep
// separate choices; the legacy global marker is read only when
// this app has no marker of its own yet (upgrade adoption, the
// bridge migrates it to the per-app keys). This shim runs in
// the host process, so Bundle.main is the host app. Used here
// only to log into the same bridge-log.txt the widget and
// bridge write.
func entitledGroups()->(alt:[String],profile:[String]){
 var alt:[String]=[]
 if let raw=Bundle.main.infoDictionary?["ALTAppGroups"]{
  let list=(raw as? [String]) ?? ((raw as? String).map{[$0]} ?? [])
  for g in list where g.hasPrefix("group.") && !alt.contains(g){ alt.append(g) }
 }
 var profile:[String]=[]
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
        let groups=ent["com.apple.security.application-groups"] as? [String] else{ continue }
  for g in groups where g.hasPrefix("group.") && !profile.contains(g){ profile.append(g) }
  // v2.7 test3: no break - merge both profile candidates
  // (appex bundle and host bundle), deduped above, same as
  // CodaWidget.swift / WidgetBridge.m. A partial appex-local
  // profile must not hide groups the host profile grants.
  // Order unchanged, so the no-marker default picks exactly
  // what it picked before when both profiles agree.
 }
 return (alt,profile)
}
func newestGroupMarker(_ entitled:[String],_ choiceKey:String,_ stampKey:String)->(found:Bool,choice:String?,stamp:Double){
 var best:String?=nil; var bestStamp=0.0; var found=false
 for g in entitled{
  guard let d=UserDefaults(suiteName:g) else{ continue }
  let choice=d.string(forKey:choiceKey)
  let stamp=d.double(forKey:stampKey)
  if choice != nil || stamp>0{ found=true }
  if let choice,stamp>bestStamp,(entitled.contains(choice)||choice=="auto"){
   best=choice; bestStamp=stamp
  }
 }
 return (found,best,bestStamp)
}
func resolvedGroupID(_ fallback:String)->(String,String){
 let (alt,profile)=entitledGroups()
 var entitled=alt
 for g in profile where !entitled.contains(g){ entitled.append(g) }
 let bundleID=Bundle.main.bundleIdentifier ?? ""
 var marker=newestGroupMarker(entitled,
  bundleID.isEmpty ? "widgetGroupChoice" : "widgetGroupChoice.\(bundleID)",
  bundleID.isEmpty ? "widgetGroupChoiceStamp" : "widgetGroupChoiceStamp.\(bundleID)")
 if !marker.found && !bundleID.isEmpty{
  marker=newestGroupMarker(entitled,"widgetGroupChoice","widgetGroupChoiceStamp")
 }
 if let choice=marker.choice,choice != "auto"{ return (choice,"manual") }
 if let g=alt.first{ return (g,"alt") }
 if profile.contains(fallback){ return (fallback,"profile") }
 if let g=profile.first{ return (g,"profile") }
 return (fallback,"fallback")
}
// v2.7 test3: no process-lifetime group snapshot here either
// (the old cwbResolvedGroup/cwbGroupID/cwbGroupSource lets were
// resolved once at load and unused; cwbLog already re-resolves
// per log line so a settings switch moves shim logging too).
private let cwbKind = "CodaPlayerWidget"

private func cwbLog(_ msg: String) {
    // v2.7 test: resolve per log line so a settings group switch
    // moves shim logging into the new group's bridge-log.txt too.
    let gid = resolvedGroupID("group.a4cb01159be1f588.1").0
    guard UserDefaults(suiteName: gid)?.bool(forKey: "widgetLogEnabled") == true else { return }
    guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: gid) else { return }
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

// v2.2 test (tap animation delay): cache whether our kind is in
// the current configurations (checked once at launch below), so a
// reload no longer waits on an async getCurrentConfigurations
// round-trip before it may call reloadTimelines. nil = not yet
// checked, reload by kind directly (the normal install). A cached
// false (bundle-id mismatch) keeps the reloadAllTimelines
// fallback exactly as before.
private var cwbCachedHasKind: Bool? = nil

@_cdecl("CWBLogWidgetConfigs")
public func CWBLogWidgetConfigs() {
    let bundle = Bundle.main.bundleIdentifier ?? "?"
    cwbLog("configs query bundle=\(bundle) mainThread=\(Thread.isMainThread)")
    WidgetCenter.shared.getCurrentConfigurations { result in
        switch result {
        case .success(let configs):
            let desc = configs.map { "\($0.kind)/\($0.family)" }.joined(separator: ",")
            cwbCachedHasKind = configs.contains { $0.kind == cwbKind }
            cwbLog("configs result count=\(configs.count) [\(desc)] hasKind=\(cwbCachedHasKind!) bundle=\(bundle)")
        case .failure(let error):
            cwbLog("configs error \(error) bundle=\(bundle)")
        }
    }
}

@_cdecl("CWBReloadWidgetTimelines")
public func CWBReloadWidgetTimelines() {
    let bundle = Bundle.main.bundleIdentifier ?? "?"
    // One reload only, issued immediately: bridge11 called
    // reloadTimelines(ofKind:) AND reloadAllTimelines() back to
    // back, double-spending whatever budget/deferral accounting
    // the system applies, and the old per-reload configs query
    // delayed every reload (incl. tap state flips) behind an
    // async round-trip. The launch-time configs check above
    // caches hasKind for the id-mismatch fallback.
    if cwbCachedHasKind == false {
        WidgetCenter.shared.reloadAllTimelines()
        cwbLog("reload called mode=all cachedHasKind=false bundle=\(bundle) mainThread=\(Thread.isMainThread)")
    } else {
        WidgetCenter.shared.reloadTimelines(ofKind: cwbKind)
        cwbLog("reload called mode=kind kind=\(cwbKind) cachedHasKind=\(cwbCachedHasKind.map(String.init) ?? "unknown") bundle=\(bundle) mainThread=\(Thread.isMainThread)")
    }
}
