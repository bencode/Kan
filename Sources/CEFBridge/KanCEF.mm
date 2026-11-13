#import "KanCEF.h"

#include <map>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"
#include "include/wrapper/cef_library_loader.h"

@interface KanApplication () <CefAppProtocol> {
  BOOL handlingSendEvent_;
}
@end

@implementation KanApplication
- (BOOL)isHandlingSendEvent {
  return handlingSendEvent_;
}
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  handlingSendEvent_ = handlingSendEvent;
}
- (void)sendEvent:(NSEvent *)event {
  CefScopedSendingEvent sendingEventScoper;
  [super sendEvent:event];
}
@end

@interface KanBrowser ()
- (void)didCreate:(CefRefPtr<CefBrowser>)browser;
- (void)didClose;
- (void)updateURL:(NSString *)url;
- (void)updateTitle:(NSString *)title;
- (void)updateLoading:(BOOL)loading back:(BOOL)back forward:(BOOL)forward;
- (void)devToolsResult:(int)messageId success:(BOOL)success json:(NSString *)json;
@end

namespace {

CefScopedLibraryLoader *g_loader = nullptr;
int g_live = 0;
bool g_inWork = false;

NSString *ToNS(const CefString &s) {
  return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @"";
}

void DoWork() {
  if (g_inWork) return;
  g_inWork = true;
  CefDoMessageLoopWork();
  g_inWork = false;
}

class KanApp : public CefApp, public CefBrowserProcessHandler {
 public:
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
  void OnBeforeCommandLineProcessing(const CefString &process_type,
                                     CefRefPtr<CefCommandLine> command_line) override {
    // Development builds are ad-hoc signed; a real Keychain entry would prompt
    // on every rebuild. Revisit once Kan is properly signed.
    command_line->AppendSwitch("use-mock-keychain");
  }
  void OnScheduleMessagePumpWork(int64_t delay_ms) override {
    if (delay_ms <= 0) {
      dispatch_async(dispatch_get_main_queue(), ^{ DoWork(); });
    } else {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay_ms * NSEC_PER_MSEC),
                     dispatch_get_main_queue(), ^{ DoWork(); });
    }
  }
  IMPLEMENT_REFCOUNTING(KanApp);
};

class KanClient : public CefClient,
                  public CefLifeSpanHandler,
                  public CefDisplayHandler,
                  public CefLoadHandler {
 public:
  explicit KanClient(KanBrowser *owner) : owner_(owner) {}

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    g_live++;
    [owner_ didCreate:browser];
  }
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    g_live--;
    [owner_ didClose];
  }
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                     const CefString &target_url, const CefString &target_frame_name,
                     WindowOpenDisposition disposition, bool user_gesture,
                     const CefPopupFeatures &features, CefWindowInfo &window_info,
                     CefRefPtr<CefClient> &client, CefBrowserSettings &settings,
                     CefRefPtr<CefDictionaryValue> &extra_info,
                     bool *no_javascript_access) override {
    // Every popup becomes a Kan tab; CEF never opens its own window.
    KanBrowser *owner = owner_;
    [owner.delegate browser:owner
         wantsNewTabWithURL:ToNS(target_url)
                 foreground:disposition != CEF_WOD_NEW_BACKGROUND_TAB];
    return true;
  }
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const CefString &url) override {
    if (frame->IsMain()) [owner_ updateURL:ToNS(url)];
  }
  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString &title) override {
    [owner_ updateTitle:ToNS(title)];
  }
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool isLoading, bool canGoBack,
                            bool canGoForward) override {
    [owner_ updateLoading:isLoading back:canGoBack forward:canGoForward];
  }

 private:
  __weak KanBrowser *owner_;
  IMPLEMENT_REFCOUNTING(KanClient);
};

class KanDevToolsObserver : public CefDevToolsMessageObserver {
 public:
  explicit KanDevToolsObserver(KanBrowser *owner) : owner_(owner) {}
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id, bool success,
                              const void *result, size_t result_size) override {
    NSString *json = result ? [[NSString alloc] initWithBytes:result
                                                       length:result_size
                                                     encoding:NSUTF8StringEncoding]
                            : @"{}";
    [owner_ devToolsResult:message_id success:success json:json ?: @"{}"];
  }

 private:
  __weak KanBrowser *owner_;
  IMPLEMENT_REFCOUNTING(KanDevToolsObserver);
};

}  // namespace

@implementation KanCEF

+ (BOOL)startWithRemoteDebuggingPort:(int)port cachePath:(NSString *)cachePath {
  g_loader = new CefScopedLibraryLoader();
  if (!g_loader->LoadInMain()) {
    NSLog(@"[kan] failed to load CEF framework");
    return NO;
  }
  NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
  int argc = (int)args.count;
  char **argv = (char **)calloc(argc + 1, sizeof(char *));
  for (int i = 0; i < argc; i++) argv[i] = strdup(args[i].UTF8String);
  CefMainArgs mainArgs(argc, argv);

  CefSettings settings;
  settings.no_sandbox = 1;
  settings.external_message_pump = 1;
  settings.remote_debugging_port = port;
  settings.log_severity = LOGSEVERITY_WARNING;
  CefString(&settings.root_cache_path) = cachePath.UTF8String;
  CefString(&settings.cache_path) = cachePath.UTF8String;

  CefRefPtr<KanApp> app(new KanApp());
  if (!CefInitialize(mainArgs, settings, app, nullptr)) {
    NSLog(@"[kan] CefInitialize failed");
    return NO;
  }
  // Fallback pump, as cefclient's external pump does.
  [NSTimer scheduledTimerWithTimeInterval:1.0 / 30
                                  repeats:YES
                                    block:^(NSTimer *timer) { DoWork(); }];
  return YES;
}

+ (void)shutdown {
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
  while (g_live > 0 && deadline.timeIntervalSinceNow > 0) {
    DoWork();
    [NSThread sleepForTimeInterval:0.01];
  }
  CefShutdown();
  delete g_loader;
  g_loader = nullptr;
}

@end

@implementation KanBrowser {
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<KanClient> client_;
  CefRefPtr<CefRegistration> devtoolsRegistration_;
  __weak NSView *parent_;
  BOOL hidden_;
  NSString *pendingURL_;
  int nextMessageId_;
  NSMutableDictionary<NSNumber *, KanDevToolsCompletion> *pending_;
  NSMutableArray *queued_;  // devtools calls issued before the browser existed
}

- (instancetype)initWithParent:(NSView *)parent url:(NSString *)url {
  self = [super init];
  if (!self) return nil;
  parent_ = parent;
  _url = [url copy];
  _title = @"";
  _loading = YES;
  pending_ = [NSMutableDictionary dictionary];
  queued_ = [NSMutableArray array];
  client_ = new KanClient(self);
  CefWindowInfo info;
  NSSize size = parent.bounds.size;
  info.SetAsChild((__bridge CefWindowHandle)parent,
                  CefRect(0, 0, (int)size.width, (int)size.height));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings browserSettings;
  CefBrowserHost::CreateBrowser(info, client_, url.UTF8String, browserSettings, nullptr, nullptr);
  return self;
}

- (NSView *)view {
  return browser_ ? (__bridge NSView *)browser_->GetHost()->GetWindowHandle() : nil;
}

- (void)didCreate:(CefRefPtr<CefBrowser>)browser {
  browser_ = browser;
  _identifier = browser->GetIdentifier();
  devtoolsRegistration_ =
      browser->GetHost()->AddDevToolsMessageObserver(new KanDevToolsObserver(self));
  NSView *view = [self view];
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  view.frame = parent_.bounds;
  view.hidden = hidden_;
  if (pendingURL_) {
    [self loadURL:pendingURL_];
    pendingURL_ = nil;
  }
  NSArray *queued = [queued_ copy];
  [queued_ removeAllObjects];
  for (dispatch_block_t call in queued) call();
  [self.delegate browserDidChangeState:self];
}

- (void)didClose {
  devtoolsRegistration_ = nullptr;
  browser_ = nullptr;
  for (KanDevToolsCompletion completion in pending_.allValues)
    completion(NO, @"{\"message\":\"tab closed\"}");
  [pending_ removeAllObjects];
}

- (void)updateURL:(NSString *)url {
  _url = [url copy];
  [self.delegate browserDidChangeState:self];
}

- (void)updateTitle:(NSString *)title {
  _title = [title copy];
  [self.delegate browserDidChangeState:self];
}

- (void)updateLoading:(BOOL)loading back:(BOOL)back forward:(BOOL)forward {
  _loading = loading;
  _canGoBack = back;
  _canGoForward = forward;
  [self.delegate browserDidChangeState:self];
}

- (void)setHidden:(BOOL)hidden {
  hidden_ = hidden;
  [self view].hidden = hidden;
  if (browser_) browser_->GetHost()->WasHidden(hidden);
}

- (void)focus {
  NSView *view = [self view];
  if (view) [view.window makeFirstResponder:view];
  if (browser_) browser_->GetHost()->SetFocus(true);
}

- (void)loadURL:(NSString *)url {
  if (browser_) {
    browser_->GetMainFrame()->LoadURL(url.UTF8String);
  } else {
    pendingURL_ = [url copy];
  }
}

- (void)goBack {
  if (browser_) browser_->GoBack();
}
- (void)goForward {
  if (browser_) browser_->GoForward();
}
- (void)reload {
  if (browser_) browser_->Reload();
}
- (void)stop {
  if (browser_) browser_->StopLoad();
}

- (void)showDevTools {
  if (!browser_) return;
  CefWindowInfo info;
  CefBrowserSettings settings;
  browser_->GetHost()->ShowDevTools(info, nullptr, settings, CefPoint());
}

- (void)close {
  if (browser_) browser_->GetHost()->CloseBrowser(true);
}

- (void)devToolsMethod:(NSString *)method
                params:(NSString *)paramsJSON
            completion:(KanDevToolsCompletion)completion {
  if (!browser_) {
    __weak KanBrowser *weakSelf = self;
    [queued_ addObject:^{
      [weakSelf devToolsMethod:method params:paramsJSON completion:completion];
    }];
    return;
  }
  id params = @{};
  if (paramsJSON.length) {
    params = [NSJSONSerialization JSONObjectWithData:[paramsJSON dataUsingEncoding:NSUTF8StringEncoding]
                                             options:0
                                               error:nil];
    if (![params isKindOfClass:NSDictionary.class]) {
      completion(NO, @"{\"message\":\"params must be a JSON object\"}");
      return;
    }
  }
  int messageId = ++nextMessageId_;
  NSData *message = [NSJSONSerialization dataWithJSONObject:@{@"id" : @(messageId), @"method" : method, @"params" : params}
                                                    options:0
                                                      error:nil];
  pending_[@(messageId)] = completion;
  if (!browser_->GetHost()->SendDevToolsMessage(message.bytes, message.length)) {
    [pending_ removeObjectForKey:@(messageId)];
    completion(NO, @"{\"message\":\"devtools message rejected\"}");
  }
}

- (void)devToolsResult:(int)messageId success:(BOOL)success json:(NSString *)json {
  KanDevToolsCompletion completion = pending_[@(messageId)];
  if (!completion) return;
  [pending_ removeObjectForKey:@(messageId)];
  completion(success, json);
}

@end
