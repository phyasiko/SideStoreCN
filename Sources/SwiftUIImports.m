// Rebinds SwiftUI's text initializers and font factories only inside the
// bundled SideStore guest executable (SideStoreApp.framework). LiveContainer
// preloads tweaks with dlopen(), which does not apply a new static __interpose
// table to images that are loaded later, so litehook rewrites the guest's
// symbol imports instead.
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <string.h>
#import "litehook.h"

// Addresses only; every Swift value and call stays in Swift (SwiftUITextBridge.swift).
extern void SCNSwiftUITextStringProtocol(void);
extern void SCNSwiftUIKeyLiteral(void);
extern void SCNSwiftUIKeyValue(void);
extern void SCNOriginalTextStringProtocol(void)
    __asm__("_$s7SwiftUI4TextVyACxcSyRzlufC");
extern void SCNOriginalKeyLiteral(void)
    __asm__("_$s7SwiftUI18LocalizedStringKeyV13stringLiteralACSS_tcfC");
extern void SCNOriginalKeyValue(void)
    __asm__("_$s7SwiftUI18LocalizedStringKeyVyACSScfC");

// SwiftUI font factories (all imported by SideStoreApp.framework).
extern void SCNSwiftFontSystem(void);
extern void SCNSwiftFontSystemOptional(void);
extern void SCNSwiftFontHeadline(void);
extern void SCNOriginalFontSystem(void)
    __asm__("_$s7SwiftUI4FontV6system4size6weight6designAC12CoreGraphics7CGFloatV_AC6WeightVAC6DesignOtFZ");
extern void SCNOriginalFontSystemOptional(void)
    __asm__("_$s7SwiftUI4FontV6system4size6weight6designAC12CoreGraphics7CGFloatV_AC6WeightVSgAC6DesignOSgtFZ");
extern void SCNOriginalFontHeadline(void)
    __asm__("_$s7SwiftUI4FontV8headlineACvgZ");

static void SCNBindSwiftUIImports(const struct mach_header *header, intptr_t slide) {
    (void)slide;
    if (header == NULL) return;
    Dl_info image;
    if (dladdr(header, &image) == 0 || image.dli_fname == NULL) return;
    if (strstr(image.dli_fname, "/SideStoreApp.framework/") == NULL) return;

    // Never rewrite this dylib's own imports: the Swift wrappers rely on the
    // stock initializers for fallbacks and must not recurse into themselves.
    litehook_rebind_symbol((const mach_header_u *)header,
                           SCNOriginalTextStringProtocol,
                           SCNSwiftUITextStringProtocol,
                           NULL);
    litehook_rebind_symbol((const mach_header_u *)header,
                           SCNOriginalKeyLiteral,
                           SCNSwiftUIKeyLiteral,
                           NULL);
    litehook_rebind_symbol((const mach_header_u *)header,
                           SCNOriginalKeyValue,
                           SCNSwiftUIKeyValue,
                           NULL);

    // SwiftUI font softening for settings pages. Rebinding happens once when
    // the guest image is added; the wrappers run only when SwiftUI builds a
    // Font value, never on the text-shaping or drawing hot path.
    litehook_rebind_symbol((const mach_header_u *)header,
                           SCNOriginalFontSystem,
                           SCNSwiftFontSystem,
                           NULL);
    litehook_rebind_symbol((const mach_header_u *)header,
                           SCNOriginalFontSystemOptional,
                           SCNSwiftFontSystemOptional,
                           NULL);
    litehook_rebind_symbol((const mach_header_u *)header,
                           SCNOriginalFontHeadline,
                           SCNSwiftFontHeadline,
                           NULL);
}

__attribute__((constructor))
static void SCNRegisterSwiftUIImports(void) {
    // Visits images already loaded, then fires again when SideStoreApp.framework
    // is dlopened by LCBootstrap for the built-in SideStore guest.
    _dyld_register_func_for_add_image(SCNBindSwiftUIImports);
}
