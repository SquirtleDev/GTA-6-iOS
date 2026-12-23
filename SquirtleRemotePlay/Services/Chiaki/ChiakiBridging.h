// Bridging header for the chiaki native seam (Native/ChiakiNative).
// Only active in the chiaki build (project.chiaki.yml overlay sets
// SWIFT_OBJC_BRIDGING_HEADER + CHIAKI_NATIVE_LINKED + header search
// paths). In the default UI-only build the header is not found and this
// file is inert, so the scaffold IPA keeps building without native code.
#if __has_include("srp_chiaki.h")
#import "srp_chiaki.h"
#endif
