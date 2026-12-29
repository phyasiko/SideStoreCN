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
