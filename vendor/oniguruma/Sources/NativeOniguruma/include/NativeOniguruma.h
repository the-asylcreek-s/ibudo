#ifndef NATIVE_ONIGURUMA_H
#define NATIVE_ONIGURUMA_H

#include <JavaScriptCore/JavaScriptCore.h>

/// Defines `globalThis.__ibudoOniguruma`, the native scanner Shiki's engine shim calls.
/// The context must stay confined to one thread; objects it creates are freed by its garbage collector.
void ibudo_oniguruma_install(JSGlobalContextRef context);

#endif
