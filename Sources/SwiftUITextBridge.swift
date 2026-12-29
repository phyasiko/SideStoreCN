import SwiftUI

// SwiftUI resolves Text / LocalizedStringKey literals inside its own framework
// without going through NSBundle or UIKit, so settings sub-pages hosted in
// UIHostingController stayed English. These wrappers replace three imports in
// the bundled SideStoreApp.framework executable (see SwiftUIImports.m) and
// delegate the lookup to SideStoreCN's embedded / hot-updated dictionary.
//
// Parameters stay consuming (__owned) to match SwiftUI's native ABI exactly.
// This dylib's own imports are never rebound, so every fallback call below
// still reaches Apple's stock implementation.

@inline(__always)
private func scnTranslated(_ source: String) -> String? {
    guard let translated = SCNTranslateSwiftUIText(source), translated != source else {
        return nil
    }
    return translated
}

/// Replacement for `Text.init<S: StringProtocol>(_:)` — dynamic `Text(value)`.
@_silgen_name("SCNSwiftUITextStringProtocol")
public func scnTextStringProtocol<S: StringProtocol>(_ content: __owned S) -> Text {
    if let translated = scnTranslated(String(content)) {
        return Text(verbatim: translated)
    }
    return Text(content)
}

/// Replacement for `LocalizedStringKey.init(stringLiteral:)` — `Text("literal")`.
@_silgen_name("SCNSwiftUIKeyLiteral")
public func scnKeyLiteral(_ content: __owned String) -> LocalizedStringKey {
    LocalizedStringKey(stringLiteral: scnTranslated(content) ?? content)
}

/// Replacement for `LocalizedStringKey.init(_:)` — `LocalizedStringKey(value)`.
@_silgen_name("SCNSwiftUIKeyValue")
public func scnKeyValue(_ content: __owned String) -> LocalizedStringKey {
    LocalizedStringKey(scnTranslated(content) ?? content)
}

// MARK: - SwiftUI Font Weight Bridge
//
// SwiftUI resolves fonts inside its own framework, so UIKit font hooks never
// reach settings sub-pages hosted by UIHostingController. These wrappers
// replace only the font factory symbols imported by SideStoreApp.framework
// (see SwiftUIImports.m); they run when a view builds its Font value, never
// during text shaping or per-frame drawing, so the runtime cost is negligible.
//
// Only settings-row typography is softened: 15–18 pt system fonts requested as
// semibold/bold become medium (matching the UIKit settings list) and the
// headline style becomes body-medium. Everything else passes through untouched.

@inline(__always)
private func scnSoftenedWeight(_ weight: Font.Weight) -> Font.Weight {
    (weight == .bold || weight == .semibold) ? .medium : weight
}

@inline(__always)
private func scnShouldSoften(size: CGFloat) -> Bool {
    size >= 15 && size <= 18
}

/// Replacement for `Font.system(size:weight:design:)` (non-optional weight).
@_silgen_name("SCNSwiftFontSystem")
public func scnFontSystem(_ size: CGFloat, _ weight: Font.Weight, _ design: Font.Design) -> Font {
    var adjusted = weight
    if scnShouldSoften(size: size) {
        adjusted = scnSoftenedWeight(weight)
    }
    if adjusted != weight {
        SCNNotifySwiftUIFontBridge()
        return Font.system(size: size, weight: adjusted, design: design)
    }
    return Font.system(size: size, weight: weight, design: design)
}

/// Replacement for `Font.system(size:weight:design:)` (optional weight).
@_silgen_name("SCNSwiftFontSystemOptional")
public func scnFontSystemOptional(_ size: CGFloat, _ weight: Font.Weight?, _ design: Font.Design) -> Font {
    guard let weight else {
        return Font.system(size: size, design: design)
    }
    var adjusted = weight
    if scnShouldSoften(size: size) {
        adjusted = scnSoftenedWeight(weight)
    }
    if adjusted != weight {
        SCNNotifySwiftUIFontBridge()
    }
    return Font.system(size: size, weight: adjusted, design: design)
}

// Only static font factories are rebound (no self-passing method ABI
// involved), which keeps the calling convention identical to SwiftUI's own.

/// Replacement for `Font.headline` (17 pt semibold by default).
@_silgen_name("SCNSwiftFontHeadline")
public func scnFontHeadline() -> Font {
    SCNNotifySwiftUIFontBridge()
    return Font.body.weight(.medium)
}
