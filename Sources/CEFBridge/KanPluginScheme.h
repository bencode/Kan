// Kan plugins (kan://<plugin>/…), as both the app (KanCEF.mm) and its
// sub-processes (KanHelper/main.cc) must see them: CEF requires every process
// to register the same custom schemes, and the message router's two sides to
// use the same function names. Plain C++ (no Objective-C): the helper
// includes it too. Not in include/, which SwiftPM exposes to Swift.
#pragma once

#include <string>

#include "include/cef_scheme.h"
#include "include/wrapper/cef_message_router.h"

namespace kan {

// Standard and secure: each plugin is its own origin (kan://<id>), a secure
// context, with relative URLs, fetch and CORS like https.
inline void RegisterPluginScheme(CefRawPtr<CefSchemeRegistrar> registrar) {
  registrar->AddCustomScheme("kan", CEF_SCHEME_OPTION_STANDARD | CEF_SCHEME_OPTION_SECURE |
                                        CEF_SCHEME_OPTION_CORS_ENABLED | CEF_SCHEME_OPTION_FETCH_ENABLED);
}

inline bool IsPluginURL(const std::string& url) { return url.rfind("kan://", 0) == 0; }

// kanQuery carries kan.call (and kan.on) between a plugin page and Kan.
inline CefMessageRouterConfig PluginRouterConfig() {
  CefMessageRouterConfig config;
  config.js_query_function = "kanQuery";
  config.js_cancel_function = "kanQueryCancel";
  return config;
}

}  // namespace kan
