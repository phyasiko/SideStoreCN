#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Entry point used by the SwiftUI bridge. Swift calls this through the
/// imported C ABI; nil means disabled, outside a SideStore process, or no
/// exact dictionary match (the caller then keeps SwiftUI's stock behaviour).
FOUNDATION_EXPORT NSString * _Nullable SCNTranslateSwiftUIText(NSString * _Nonnull source);

/// YES only while the key window is showing the Settings navigation stack;
/// the SwiftUI font wrappers soften weights only when this returns YES.
FOUNDATION_EXPORT BOOL SCNShouldSoftenSwiftUIFont(void);

/// Called by the SwiftUI font wrappers after a weight was actually softened.
FOUNDATION_EXPORT void SCNNotifySwiftUIFontBridge(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
