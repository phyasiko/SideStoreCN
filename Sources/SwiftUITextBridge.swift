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
    // Fast reject before bridging to Objective-C: every dictionary key is
    // ASCII except the three keys starting with U+201C (UTF-8 0xE2), so
    // already-localized CJK text (UTF-8 >= 0xE4) returns here untouched.
    guard let first = source.utf8.first, first < 0x80 || first == 0xE2 else {
        return nil
    }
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

// MARK: - SwiftUI Font Weight Bridge (Settings only)
//
// SwiftUI resolves fonts inside its own framework, so UIKit label hooks never
// reach settings sub-pages hosted by UIHostingController. These wrappers
// replace the font factory symbols imported by SideStoreApp.framework (see
// SwiftUIImports.m); they run only when a view builds its Font value, never
// during text shaping or per-frame drawing.
//
// Every softening is gated by SCNShouldSoftenSwiftUIFont(): only pages in the
// Settings navigation stack change. 15-18 pt semibold/bold become medium and
// .headline becomes body-medium; all other pages keep SwiftUI's stock fonts.

@inline(__always)
private func scnAdjustedWeight(_ size: CGFloat, _ weight: Font.Weight) -> Font.Weight {
    guard size >= 15, size <= 18, weight == .semibold || weight == .bold else {
        return weight
    }
    return SCNShouldSoftenSwiftUIFont() ? .medium : weight
}

/// Replacement for `Font.system(size:weight:design:)` (non-optional weight).
@_silgen_name("SCNSwiftFontSystem")
public func scnFontSystem(_ size: CGFloat, _ weight: Font.Weight, _ design: Font.Design) -> Font {
    let adjusted = scnAdjustedWeight(size, weight)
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
    let adjusted = scnAdjustedWeight(size, weight)
    if adjusted != weight {
        SCNNotifySwiftUIFontBridge()
    }
    return Font.system(size: size, weight: adjusted, design: design)
}

/// Replacement for `Font.headline` (17 pt semibold by default).
@_silgen_name("SCNSwiftFontHeadline")
public func scnFontHeadline() -> Font {
    if SCNShouldSoftenSwiftUIFont() {
        SCNNotifySwiftUIFontBridge()
        return Font.body.weight(.medium)
    }
    return Font.headline
}
