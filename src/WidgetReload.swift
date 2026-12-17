import WidgetKit
@_cdecl("CWBReloadWidgetTimelines")
public func CWBReloadWidgetTimelines() {
    WidgetCenter.shared.reloadTimelines(ofKind: "CodaPlayerWidget")
    WidgetCenter.shared.reloadAllTimelines()
}
