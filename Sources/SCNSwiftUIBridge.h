#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Entry point used by the SwiftUI bridge. Swift calls this through the
/// imported C ABI; nil means disabled, outside a SideStore process, or no
/// exact dictionary match (the caller then keeps SwiftUI's stock behaviour).
FOUNDATION_EXPORT NSString * _Nullable SCNTranslateSwiftUIText(NSString * _Nonnull source);

/// Called by the SwiftUI font wrappers only when a font weight was actually
/// softened; flips a flag and refreshes status.json once (no hot path).
FOUNDATION_EXPORT void SCNNotifySwiftUIFontBridge(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
