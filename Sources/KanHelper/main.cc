#include <string>

#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"
#include "include/wrapper/cef_message_router.h"

namespace {

bool IsPluginURL(const std::string& url) { return url.rfind("kan://", 0) == 0; }

// Defines kan.call on plugin pages, over the message router's kanQuery. The
// browser side (CEFBridge/KanCEF.mm) runs the request as a Kan command.
const char kPluginBridge[] = R"JS((() => {
  const query = window.kanQuery;
  const call = (method, params = {}) => new Promise((resolve, reject) => query({
    request: JSON.stringify({ method, params }),
    onSuccess: result => resolve(JSON.parse(result)),
    onFailure: (code, message) => reject(new Error(message)),
  }));
  Object.defineProperty(window, "kan", { value: Object.freeze({ call }), enumerable: true });
})();)JS";

// Runs in Kan's sub-processes. In renderers it gives plugin pages (the main
// frame of a kan:// page) kan.call; other pages and frames get nothing.
class KanHelperApp : public CefApp, public CefRenderProcessHandler {
 public:
  KanHelperApp() {
    CefMessageRouterConfig config;  // keep in step with RouterConfig in KanCEF.mm
    config.js_query_function = "kanQuery";
    config.js_cancel_function = "kanQueryCancel";
    router_ = CefMessageRouterRendererSide::Create(config);
  }

  // Keep in step with KanApp::OnRegisterCustomSchemes in KanCEF.mm.
  void OnRegisterCustomSchemes(CefRawPtr<CefSchemeRegistrar> registrar) override {
    registrar->AddCustomScheme("kan", CEF_SCHEME_OPTION_STANDARD | CEF_SCHEME_OPTION_SECURE |
                                          CEF_SCHEME_OPTION_CORS_ENABLED | CEF_SCHEME_OPTION_FETCH_ENABLED);
  }

  CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

  void OnContextCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefV8Context> context) override {
    if (!frame->IsMain() || !IsPluginURL(frame->GetURL())) return;
    router_->OnContextCreated(browser, frame, context);
    CefRefPtr<CefV8Value> result;
    CefRefPtr<CefV8Exception> exception;
    context->Eval(kPluginBridge, CefString(), 0, result, exception);
  }
  void OnContextReleased(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                         CefRefPtr<CefV8Context> context) override {
    router_->OnContextReleased(browser, frame, context);
  }
  bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                CefProcessId source_process,
                                CefRefPtr<CefProcessMessage> message) override {
    return router_->OnProcessMessageReceived(browser, frame, source_process, message);
  }

 private:
  CefRefPtr<CefMessageRouterRendererSide> router_;
  IMPLEMENT_REFCOUNTING(KanHelperApp);
};

}  // namespace

int main(int argc, char* argv[]) {
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInHelper()) return 1;
  CefMainArgs main_args(argc, argv);
  CefRefPtr<KanHelperApp> app(new KanHelperApp());
  return CefExecuteProcess(main_args, app, nullptr);
}
