#include <string>

#include <unistd.h>

#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"
#include "include/wrapper/cef_message_router.h"
#include "KanPluginScheme.h"

namespace {

// Defines kan.call and kan.on on plugin pages, over the message router's
// kanQuery. The browser side (CEFBridge/KanCEF.mm) runs a call as a Kan
// command; events come back through one persistent query opened by the
// first kan.on.
const char kPluginBridge[] = R"JS((() => {
  const query = window.kanQuery;
  // Whether the person just clicked or typed (a user activation, which lasts
  // a few seconds): kept now, before page scripts run, so they cannot
  // redefine the getter. Kan counts such a call as the person's. This only
  // attributes visits: the plugin's own scripts can still call kanQuery (it
  // cannot be removed) with "gesture" set, but they can run any command
  // anyway, and web pages get neither.
  const activation = navigator.userActivation;
  const isActive = Object.getOwnPropertyDescriptor(UserActivation.prototype, "isActive").get;
  const call = (method, params = {}) => new Promise((resolve, reject) => query({
    request: JSON.stringify({ method, params, gesture: isActive.call(activation) }),
    onSuccess: result => resolve(JSON.parse(result)),
    onFailure: (code, message) => reject(new Error(message)),
  }));
  const events = ["tab.activated", "tab.updated", "statement.changed"];
  const handlers = new Map(events.map(name => [name, new Set()]));
  let subscribed = false;
  const on = (name, handler) => {
    if (!handlers.has(name)) throw new Error(`kan.on: unknown event ${name} (known: ${events.join(", ")})`);
    if (typeof handler !== "function") throw new Error("kan.on(event, handler): handler must be a function");
    handlers.get(name).add(handler);
    if (!subscribed) {
      subscribed = true;
      query({
        request: '{"subscribe":true}',
        persistent: true,
        onSuccess: message => {
          const { event, data } = JSON.parse(message);
          for (const h of handlers.get(event) ?? []) {
            try { h(data); } catch (e) { console.error(e); }
          }
        },
        onFailure: (code, message) => console.error("kan.on:", message),
      });
    }
    return () => handlers.get(name).delete(handler);
  };
  Object.defineProperty(window, "kan", { value: Object.freeze({ call, on }), enumerable: true });
})();)JS";

// Runs in Kan's sub-processes. In renderers it gives plugin pages (the main
// frame of a kan:// page) kan.call; other pages and frames get nothing.
class KanHelperApp : public CefApp, public CefRenderProcessHandler {
 public:
  KanHelperApp() : router_(CefMessageRouterRendererSide::Create(kan::PluginRouterConfig())) {}

  void OnRegisterCustomSchemes(CefRawPtr<CefSchemeRegistrar> registrar) override {
    kan::RegisterPluginScheme(registrar);
  }

  CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

  void OnContextCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefV8Context> context) override {
    if (!frame->IsMain()) return;
    // Tell Kan which process this page runs in (app.status), each time a
    // page starts: a navigation can move the tab to another process.
    CefRefPtr<CefProcessMessage> pid = CefProcessMessage::Create("kan.pid");
    pid->GetArgumentList()->SetInt(0, getpid());
    frame->SendProcessMessage(PID_BROWSER, pid);
    if (!kan::IsPluginURL(frame->GetURL())) return;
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
