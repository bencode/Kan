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
- (void)faviconURLsChanged:(NSArray<NSString *> *)urls;
- (void)renderProcessTerminated:(NSString *)reason;
- (void)becameUnresponsive:(CefRefPtr<CefUnresponsiveProcessCallback>)callback;
- (void)becameResponsive;
- (void)faviconDownloaded:(nullable NSImage *)image fromURL:(NSString *)url;
@end

namespace {

CefScopedLibraryLoader *g_loader = nullptr;
int g_live = 0;
bool g_inWork = false;

NSString *ToNS(const CefString &s) {
  return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @"";
}

NSString *ErrorJSON(NSString *message) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"message" : message} options:0 error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSString *TerminationReason(cef_termination_status_t status) {
  switch (status) {
    case TS_PROCESS_CRASHED: return @"crashed";
    case TS_PROCESS_WAS_KILLED: return @"killed";
    case TS_PROCESS_OOM: return @"oom";
    case TS_LAUNCH_FAILED: return @"launch-failed";
    case TS_INTEGRITY_FAILURE: return @"integrity-failure";
    default: return @"abnormal";
  }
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
                  public CefLoadHandler,
                  public CefRequestHandler {
 public:
  explicit KanClient(KanBrowser *owner) : owner_(owner) {}

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }

  // Renderer process lifecycle. Chromium already isolates tabs in separate
  // processes; deciding what the user and agents see afterwards is up to Kan.
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status,
                                 int error_code, const CefString &error_string) override {
    [owner_ renderProcessTerminated:TerminationReason(status)];
  }
  bool OnRenderProcessUnresponsive(CefRefPtr<CefBrowser> browser,
                                   CefRefPtr<CefUnresponsiveProcessCallback> callback) override {
    // Keep waiting until the user or an agent chooses Wait or End Page.
    [owner_ becameUnresponsive:callback];
    return true;
  }
  void OnRenderProcessResponsive(CefRefPtr<CefBrowser> browser) override {
    [owner_ becameResponsive];
  }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    g_live++;
    [owner_ didCreate:browser];
  }
  // CEF's default (false) sends performClose: to the top-level NSWindow, which
  // assumes one browser per window. Kan hosts many tabs in one window, so the
  // close is completed by tearing down only this browser's view.
  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    NSView *view = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
    dispatch_async(dispatch_get_main_queue(), ^{ [view removeFromSuperview]; });
    return true;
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
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser,
                          const std::vector<CefString> &icon_urls) override {
    NSMutableArray<NSString *> *urls = [NSMutableArray array];
    for (const auto &u : icon_urls) [urls addObject:ToNS(u)];
    [owner_ faviconURLsChanged:urls];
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

class KanFaviconCallback : public CefDownloadImageCallback {
 public:
  explicit KanFaviconCallback(KanBrowser *owner) : owner_(owner) {}
  void OnDownloadImageFinished(const CefString &image_url, int http_status_code,
                               CefRefPtr<CefImage> image) override {
    NSImage *result = nil;
    if (image && !image->IsEmpty()) {
      int w = 0, h = 0;
      CefRefPtr<CefBinaryValue> png = image->GetAsPNG(2.0f, true, w, h);
      if (png && png->GetSize() > 0) {
        NSMutableData *data = [NSMutableData dataWithLength:png->GetSize()];
        png->GetData(data.mutableBytes, data.length, 0);
        result = [[NSImage alloc] initWithData:data];
        result.size = NSMakeSize(16, 16);
      }
    }
    [owner_ faviconDownloaded:result fromURL:ToNS(image_url)];
  }

 private:
  __weak KanBrowser *owner_;
  IMPLEMENT_REFCOUNTING(KanFaviconCallback);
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
  NSString *_faviconURL;
  CefRefPtr<CefUnresponsiveProcessCallback> unresponsive_;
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

- (void)setPageState:(KanPageState)state reason:(NSString *)reason {
  if (_pageState == state && [reason isEqualToString:_crashReason ?: @""]) return;
  _pageState = state;
  _crashReason = [reason copy];
  if ([self.delegate respondsToSelector:@selector(browserDidChangePageState:)])
    [self.delegate browserDidChangePageState:self];
}

- (void)renderProcessTerminated:(NSString *)reason {
  unresponsive_ = nullptr;
  [self setPageState:KanPageStateCrashed reason:reason];
  // Nothing will ever answer calls that were waiting on the dead renderer.
  NSDictionary<NSNumber *, KanDevToolsCompletion> *pending = [pending_ copy];
  [pending_ removeAllObjects];
  for (KanDevToolsCompletion completion in pending.allValues) completion(NO, [self crashedError]);
}

- (void)becameUnresponsive:(CefRefPtr<CefUnresponsiveProcessCallback>)callback {
  unresponsive_ = callback;
  [self setPageState:KanPageStateUnresponsive reason:nil];
}

- (void)becameResponsive {
  unresponsive_ = nullptr;
  if (_pageState == KanPageStateUnresponsive) [self setPageState:KanPageStateOK reason:nil];
}

- (NSString *)crashedError {
  return ErrorJSON([NSString stringWithFormat:@"tab crashed (%@); reload to recover", _crashReason ?: @"abnormal"]);
}

- (BOOL)terminateUnresponsive {
  if (!unresponsive_) return NO;
  CefRefPtr<CefUnresponsiveProcessCallback> callback = unresponsive_;
  unresponsive_ = nullptr;
  callback->Terminate();
  return YES;
}

- (void)keepWaiting {
  if (!unresponsive_) return;
  CefRefPtr<CefUnresponsiveProcessCallback> callback = unresponsive_;
  unresponsive_ = nullptr;
  callback->Wait();
  [self setPageState:KanPageStateOK reason:nil];
}

- (void)faviconURLsChanged:(NSArray<NSString *> *)urls {
  _faviconURL = urls.firstObject;
  if (!_faviconURL || !browser_) {
    [self faviconDownloaded:nil fromURL:@""];
    return;
  }
  browser_->GetHost()->DownloadImage(_faviconURL.UTF8String, true, 32, false,
                                     new KanFaviconCallback(self));
}

- (void)faviconDownloaded:(NSImage *)image fromURL:(NSString *)url {
  if (image && ![url isEqualToString:_faviconURL ?: @""]) return;  // stale download
  _favicon = image;
  if ([self.delegate respondsToSelector:@selector(browser:didChangeFavicon:)])
    [self.delegate browser:self didChangeFavicon:image];
}

- (void)updateURL:(NSString *)url {
  // Drop the old site's icon when the host changes; the new page reports its own.
  if (![[NSURL URLWithString:url].host ?: @"" isEqualToString:[NSURL URLWithString:_url].host ?: @""] && _favicon) {
    _favicon = nil;
    _faviconURL = nil;
    if ([self.delegate respondsToSelector:@selector(browser:didChangeFavicon:)])
      [self.delegate browser:self didChangeFavicon:nil];
  }
  _url = [url copy];
  [self.delegate browserDidChangeState:self];
}

- (void)updateTitle:(NSString *)title {
  _title = [title copy];
  [self.delegate browserDidChangeState:self];
}

- (void)updateLoading:(BOOL)loading back:(BOOL)back forward:(BOOL)forward {
  if (loading && _pageState == KanPageStateCrashed) [self setPageState:KanPageStateOK reason:nil];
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
               timeout:(NSTimeInterval)timeout
            completion:(KanDevToolsCompletion)completion {
  if (!browser_) {
    __weak KanBrowser *weakSelf = self;
    [queued_ addObject:^{
      [weakSelf devToolsMethod:method params:paramsJSON timeout:timeout completion:completion];
    }];
    return;
  }
  if (_pageState == KanPageStateCrashed) {
    completion(NO, [self crashedError]);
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
    completion(NO, ErrorJSON(@"devtools message rejected"));
    return;
  }
  __weak KanBrowser *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [weakSelf devToolsTimedOut:messageId after:timeout];
  });
}

- (void)devToolsTimedOut:(int)messageId after:(NSTimeInterval)timeout {
  KanDevToolsCompletion completion = pending_[@(messageId)];
  if (!completion) return;
  [pending_ removeObjectForKey:@(messageId)];
  completion(NO, ErrorJSON([NSString stringWithFormat:@"timed out after %gs", timeout]));
}

- (void)devToolsResult:(int)messageId success:(BOOL)success json:(NSString *)json {
  KanDevToolsCompletion completion = pending_[@(messageId)];
  if (!completion) return;
  [pending_ removeObjectForKey:@(messageId)];
  completion(success, json);
}

@end
