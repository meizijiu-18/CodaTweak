import UIKit

/// CodaTweak v2.5 test bridge: Theseus liquid glass for iOS < 26 only.
/// The Objective-C side gates every call on the system version, so on
/// iOS 26+ none of this is ever created and the existing private-lens /
/// UIGlassEffect paths run exactly as in v2.4. Function, geometry,
/// gestures and hit areas stay with the existing bar code; this only
/// supplies the glass material layer underneath the existing content.
///
/// v2.5 test2 (iOS 18 TrollStore report: bars stayed plain grey
/// frost, log had no FG THESEUS line): the only FG THESEUS log was
/// on drag-lens lift, so a rest-state failure was invisible. This
/// build (a) forces true refraction + high quality so Low Power
/// Mode / thermal state cannot silently downgrade the material to
/// cheap approximation (the report screenshot showed a yellow
/// battery), and (b) exposes a probe string the ObjC side logs at
/// install and on refresh: bridge hit, frame, window, source,
/// rendering state, fallback/policy/environment values.
///
/// v2.5 test3 self-heal: configuration is re-asserted on every
/// make/attach/probe (not just once), attach always rebinds the
/// source (even when the view identity is unchanged, so a stale
/// renderer source is replaced), restores continuous update and
/// resumes rendering. Reduce Transparency is still respected:
/// if it forces the fallback material, the probe says so
/// (fallback=1 reduceTransparency=1) instead of hiding it.
@objc(CodaTheseusGlass)
public final class CodaTheseusGlass: NSObject {

    private static func ensureConfigured() {
        let settings = TheseusSettings.shared
        if settings.refractionPolicyOverride != .trueRefraction {
            settings.refractionPolicyOverride = .trueRefraction
        }
        if settings.refractionQualityOverride != .high {
            settings.refractionQualityOverride = .high
        }
        if settings.forceFallback {
            settings.forceFallback = false
        }
    }

    /// Regular bar glass (Safari capsule/buttons, scroll-collapse
    /// player/tab/capsule/pill), or the clear drag lens when `lens`.
    @objc public static func makeGlass(cornerRadius: CGFloat, lens: Bool) -> UIView {
        ensureConfigured()
        var config = lens ? TheseusConfiguration.lens : TheseusConfiguration.regular
        config.shape.cornerRadius = cornerRadius
        config.shape.padding = CGPoint(x: 18, y: 18)
        config.captureMethod = TheseusCapability.isDeviceSupported ? .layerRendering : .surfaceBased
        if lens {
            // Existing spec: icons/text inside magnify ~1.08x, no shadow.
            config.refraction.magnification = 1.08
            config.lensShadowOpacity = 0
            config.edgeEffects.rimGlow = 0
            config.edgeEffects.glareIntensity = 0
        }
        let view = TheseusView(configuration: config)
        view.isUserInteractionEnabled = false
        // Backdrop moves while scrolling; keep capturing so the glass
        // refracts what is actually under the bar.
        view.continuousUpdate = true
        return view
    }

    @objc public static func attach(_ glass: UIView, source: UIView?, excluded: UIView?) {
        ensureConfigured()
        guard let theseus = glass as? TheseusView else { return }
        if let excluded = excluded {
            theseus.setCaptureExcludedViews([excluded])
        }
        // Always rebind, even for the same source view: didSet
        // pushes the source into the renderer, healing a stale
        // renderer source after window/host rebuilds. A nil
        // source is never assigned here (the ObjC audit skips
        // attach while off-window), so the last good source is
        // preserved instead of being detached.
        if let source = source {
            theseus.sourceView = source
        }
        if !theseus.continuousUpdate {
            theseus.continuousUpdate = true
        }
        // v2.5 test8: never restart rendering while backgrounded.
        // test7 watchdog (iOS 16.4, scene-update, background):
        // renderer stops on willResignActive, but plugin refresh
        // re-attached in background and resumeRendering restarted
        // continuous capture of the SwiftUI hierarchy, looping CPU
        // until the 10s watchdog killed the app. Foreground return
        // resumes via didBecomeActive / next refresh.
        // v2.5 test10: resume only in a genuinely foregroundActive
        // scene; during a transition applicationState can still
        // read .active while the scene is already deactivating.
        let sceneActive = theseus.window?.windowScene
            .map { $0.activationState == .foregroundActive } ?? true
        if UIApplication.shared.applicationState == .active, sceneActive {
            theseus.resumeRendering()
            theseus.invalidateBackground()
        } else {
            theseus.suspendRenderingForBackground()
        }
    }

    @objc public static func setDark(_ glass: UIView, dark: Bool) {
        guard let theseus = glass as? TheseusView else { return }
        let theme: TheseusTheme = dark ? .dark : .light
        if theseus.configuration.theme.isDark != dark {
            theseus.configuration.theme = theme
        }
    }

    @objc public static func setCornerRadius(_ glass: UIView, radius: CGFloat) {
        guard let theseus = glass as? TheseusView else { return }
        if theseus.shape.cornerRadius != radius {
            theseus.shape.cornerRadius = radius
        }
    }

    /// One-line state dump for the diagnostic log (FG THESEUS).
    @objc public static func probe(_ glass: UIView?) -> String {
        ensureConfigured()
        let settings = TheseusSettings.shared
        let env = "metal=\(TheseusCapability.isMetalAvailable ? 1 : 0) "
            + "supported=\(TheseusCapability.isDeviceSupported ? 1 : 0) "
            + "tier=\(settings.effectiveTier.rawValue) "
            + "policy=\(settings.effectiveRefractionPolicy.rawValue) "
            + "quality=\(settings.effectiveRefractionQuality.rawValue) "
            + "fallback=\(settings.shouldUseFallback ? 1 : 0) "
            + "lowPower=\(settings.isLowPowerModeActive ? 1 : 0) "
            + "reduceTransparency=\(settings.isReduceTransparencyActive ? 1 : 0) "
            + "thermal=\(ProcessInfo.processInfo.thermalState.rawValue)"
        guard let theseus = glass as? TheseusView else {
            return "glass=\(glass.map { String(describing: type(of: $0)) } ?? "nil") \(env)"
        }
        let f = theseus.frame
        let src = theseus.sourceView
        let srcDesc = src.map {
            "\(String(describing: type(of: $0))) \(Int($0.bounds.width))x\(Int($0.bounds.height)) win=\($0.window != nil ? 1 : 0)"
        } ?? "nil"
        return "frame=\(Int(f.origin.x)),\(Int(f.origin.y)) \(Int(f.width))x\(Int(f.height)) "
            + "win=\(theseus.window != nil ? 1 : 0) hidden=\(theseus.isHidden ? 1 : 0) "
            + "alpha=\(String(format: "%.2f", theseus.alpha)) "
            + "rendering=\(theseus.isRendering ? 1 : 0) "
            + "continuous=\(theseus.continuousUpdate ? 1 : 0) "
            + "capMs=\(TheseusCaptureStats.lastCaptureMs) "
            + "capRegion=\(TheseusCaptureStats.regionWidth)x\(TheseusCaptureStats.regionHeight) "
            + "capKept=\(TheseusCaptureStats.keptLayers) "
            + "capPruned=\(TheseusCaptureStats.prunedLayers) "
            + "capRestMs=\(TheseusCaptureStats.restMs) "
            + "capRenderers=\(TheseusCaptureStats.activeRenderers) "
            + "capture=\(theseus.configuration.captureMethod) "
            + "source=[\(srcDesc)] \(env)"
    }
}
