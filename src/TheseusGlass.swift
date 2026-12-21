import UIKit

/// CodaTweak v2.5 test bridge: Theseus liquid glass for iOS < 26 only.
/// The Objective-C side gates every call on the system version, so on
/// iOS 26+ none of this is ever created and the existing private-lens /
/// UIGlassEffect paths run exactly as in v2.4. Function, geometry,
/// gestures and hit areas stay with the existing bar code; this only
/// supplies the glass material layer underneath the existing content.
@objc(CodaTheseusGlass)
public final class CodaTheseusGlass: NSObject {

    /// Regular bar glass (Safari capsule/buttons, scroll-collapse
    /// player/tab/capsule/pill), or the clear drag lens when `lens`.
    @objc public static func makeGlass(cornerRadius: CGFloat, lens: Bool) -> UIView {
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

    @objc public static func attach(_ glass: UIView, source: UIView?) {
        guard let theseus = glass as? TheseusView else { return }
        if theseus.sourceView !== source {
            theseus.sourceView = source
        }
        theseus.invalidateBackground()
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
}
