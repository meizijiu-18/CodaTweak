import WidgetKit
@_cdecl("CodaWidgetBridgeReload")
public func codaWidgetBridgeReload() {
    WidgetCenter.shared.reloadAllTimelines()
}
