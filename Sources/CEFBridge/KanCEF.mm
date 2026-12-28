#import "KanCEF.h"

#include <cmath>
#include <map>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_navigation_entry.h"
#include "include/cef_parser.h"
#include "include/cef_permission_handler.h"
#include "include/cef_scheme.h"
#include "include/wrapper/cef_library_loader.h"
#include "include/wrapper/cef_message_router.h"
#include "include/wrapper/cef_stream_resource_handler.h"
#include "KanFetch.h"
#include "KanFileFetch.h"
#include "KanPluginScheme.h"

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
- (void)terminate:(id)sender {
  id delegate = self.delegate;
  if (self.readyToTerminate || ![delegate respondsToSelector:@selector(applicationRequestQuit:)]) {
    [super terminate:sender];
    return;
  }
  // Leave the current event first; the delegate calls terminate: again.
  dispatch_async(dispatch_get_main_queue(), ^{ [delegate applicationRequestQuit:self]; });
}
@end

@interface KanBrowser ()
@property(nonatomic, readwrite) BOOL capturingMedia;
- (void)didCreate:(CefRefPtr<CefBrowser>)browser;
- (void)didClose;
- (void)updateURL:(NSString *)url transition:(uint32_t)transition;
- (void)updateTitle:(NSString *)title;
- (void)updateLoading:(BOOL)loading back:(BOOL)back forward:(BOOL)forward;
- (void)devToolsResult:(int)messageId success:(BOOL)success json:(NSString *)json;
- (void)devToolsEvent:(NSString *)method json:(NSString *)json;
- (void)faviconURLsChanged:(NSArray<NSString *> *)urls;
- (void)renderProcessTerminated:(NSString *)reason;
- (void)setProcessID:(pid_t)pid;
- (void)failInPageCalls;
- (void)becameUnresponsive:(CefRefPtr<CefUnresponsiveProcessCallback>)callback;
- (void)becameResponsive;
- (BOOL)microphoneRequestedBy:(NSString *)site callback:(CefRefPtr<CefMediaAccessCallback>)callback;
- (void)settleMicrophone:(BOOL)allowed;
- (void)faviconDownloaded:(nullable NSImage *)image fromURL:(NSString *)url;
@end

@interface KanDownload ()
@property(nonatomic, readwrite) uint32_t identifier;
@property(nonatomic, readwrite, copy) NSString *url;
@property(nonatomic, readwrite, copy) NSString *suggestedName;
@property(nonatomic, readwrite, copy) NSString *path;
@property(nonatomic, readwrite) KanDownloadState state;
@property(nonatomic, readwrite) int64_t receivedBytes;
@property(nonatomic, readwrite) int64_t totalBytes;
@end

@implementation KanDownload
@end

namespace {

CefScopedLibraryLoader *g_loader = nullptr;
int g_live = 0;
// Every KanBrowser whose CEF browser exists (tabs, side panels, DevTools,
// plugin backgrounds), for app.status.
NSHashTable<KanBrowser *> *g_browsers = [NSHashTable weakObjectsHashTable];
bool g_inWork = false;

NSString *ToNS(const CefString &s) {
  return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @"";
}

/// "https://host[:port]" of a web page's URL or origin; nil for anything else.
NSString *WebSite(const CefString &url) {
  CefURLParts parts;
  if (!CefParseURL(url, parts)) return nil;
  NSString *scheme = ToNS(CefString(&parts.scheme)), *host = ToNS(CefString(&parts.host));
  NSString *port = ToNS(CefString(&parts.port));
  if (![@[ @"http", @"https" ] containsObject:scheme] || host.length == 0) return nil;
  return [NSString stringWithFormat:@"%@://%@%@%@", scheme, host, port.length ? @":" : @"", port];
}

NSString *ErrorJSON(NSString *message) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"message" : message} options:0 error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

// MARK: Plugins (kan://<plugin>/…)

using kan::IsPluginURL;

KanPluginResolver g_pluginResolver = nil;
__weak id<KanDownloadDelegate> g_downloadDelegate = nil;

/// "kan://<plugin>" for a plugin URL, "" otherwise.
std::string PluginOrigin(const std::string &url) {
  if (!IsPluginURL(url)) return "";
  size_t end = url.find_first_of("/?#", 6);
  return url.substr(0, end);
}

/// The plugin's id: the URL's host.
NSString *PluginId(const std::string &url) {
  std::string origin = PluginOrigin(url);
  return origin.empty() ? @"" : [NSString stringWithUTF8String:origin.substr(6).c_str()] ?: @"";
}

/// Whether a page may open a plugin page. As Chrome keeps web pages away
/// from chrome:// pages: the person (address bar, Kan itself), back/forward
/// and plugin pages may; links, forms, redirects and scripts on web pages
/// may not, since a plugin page can run any Kan command.
bool MayOpenPlugin(const std::string &opener, cef_transition_type_t transition, bool is_redirect) {
  if (IsPluginURL(opener)) return true;
  if (is_redirect) return false;
  if (transition & TT_FORWARD_BACK_FLAG) return true;
  return (transition & TT_SOURCE_MASK) == TT_EXPLICIT;
}

CefRefPtr<CefResourceHandler> PlainResponse(int status, const std::string &text) {
  return new CefStreamResourceHandler(status, status == 404 ? "Not Found" : "Forbidden", "text/plain",
                                      CefResponse::HeaderMap(),
                                      CefStreamReader::CreateForData((void *)text.data(), text.size()));
}

/// Serves kan://<plugin>/<path> from the plugin's folder (the resolver
/// finds the file). A plugin's files load only into its own pages.
class KanPluginSchemeFactory : public CefSchemeHandlerFactory {
 public:
  CefRefPtr<CefResourceHandler> Create(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                       const CefString &scheme_name,
                                       CefRefPtr<CefRequest> request) override {
    std::string url = request->GetURL();
    cef_resource_type_t type = request->GetResourceType();
    bool page = type == RT_MAIN_FRAME || type == RT_SUB_FRAME;
    // Who asks: the frame, or, for files fetched while the page is still
    // committing (module scripts, preloads), the request's Origin header or
    // referrer, which only the plugin's own pages can set to its origin.
    std::string origin = PluginOrigin(url);
    bool own = frame && PluginOrigin(frame->GetURL()) == origin;
    own = own || PluginOrigin(request->GetReferrerURL()) == origin;
    own = own || PluginOrigin(request->GetHeaderByName("Origin")) == origin;
    if (!page && !own) {
      return PlainResponse(403, "kan: a plugin's files load only into its own pages");
    }
    CefURLParts parts;
    if (!CefParseURL(url, parts)) return PlainResponse(404, "kan: bad address " + url);
    std::string path = CefString(&parts.path);
    // Kan fetching for the plugin (KanFetch.h): for its pages' requests,
    // never as a page, where what came back would run as the plugin.
    if (path == kan::kFetchPath) {
      if (page || !own) return PlainResponse(403, "kan: _kan/fetch answers only a plugin's own pages' requests");
      NSURLComponents *components = [NSURLComponents componentsWithString:@(url.c_str())];
      NSString *target = nil;
      for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"url"]) target = item.value;
      }
      std::string address = target ? std::string(target.UTF8String) : "";
      CefURLParts target_parts;
      if (CefParseURL(address, target_parts) && kan::Lower(CefString(&target_parts.scheme)) == "file") {
        return new kan::FileFetchHandler(address);
      }
      return new kan::FetchHandler(address);
    }
    NSString *plugin = PluginId(url);
    NSString *decoded = [[NSString stringWithUTF8String:path.c_str()] stringByRemovingPercentEncoding];
    if (!g_pluginResolver || !decoded) return PlainResponse(404, "kan: no such file " + url);
    BOOL found = NO;
    NSString *result = g_pluginResolver(plugin, decoded, &found);
    if (!found) return PlainResponse(404, std::string("kan: ") + result.UTF8String);
    CefRefPtr<CefStreamReader> stream = CefStreamReader::CreateForFile(result.UTF8String);
    if (!stream) return PlainResponse(404, "kan: cannot read " + url);
    std::string mime = CefGetMimeType(result.pathExtension.UTF8String);
    return new CefStreamResourceHandler(mime.empty() ? "application/octet-stream" : mime, stream);
  }

  IMPLEMENT_REFCOUNTING(KanPluginSchemeFactory);
};

/// `kan.call` on a plugin page arrives here (through the message router)
/// and goes to the delegate, which runs it as a command. `kan.on` arrives
/// as one persistent query, {"subscribe":true}, that stays open while the
/// page lives; events go out through it (Send).
class KanPluginCallHandler : public CefMessageRouterBrowserSide::Handler {
 public:
  explicit KanPluginCallHandler(KanBrowser *owner) : owner_(owner) {}

  bool OnQuery(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int64_t query_id,
               const CefString &request, bool persistent, CefRefPtr<Callback> callback) override {
    // The renderer only defines kan.call on plugin pages; check here too,
    // where a compromised renderer cannot lie about its frame.
    std::string url = frame->GetURL();
    if (!frame->IsMain() || !IsPluginURL(url)) {
      callback->Failure(403, "kan.call is only available to Kan plugins");
      return true;
    }
    if (persistent && request == "{\"subscribe\":true}") {
      subscribers_[query_id] = callback;
      return true;
    }
    KanBrowser *owner = owner_;
    id<KanBrowserDelegate> delegate = owner.delegate;
    if (![delegate respondsToSelector:@selector(browser:pluginCall:from:reply:)]) {
      callback->Failure(500, "kan.call is unavailable");
      return true;
    }
    [delegate browser:owner
           pluginCall:ToNS(request)
                 from:PluginId(url)
                reply:^(BOOL success, NSString *result) {
                  if (success) {
                    callback->Success(result.UTF8String);
                  } else {
                    callback->Failure(1, result.UTF8String);
                  }
                }];
    return true;
  }

  /// The page navigated or closed (or a subscription ended).
  void OnQueryCanceled(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int64_t query_id) override {
    subscribers_.erase(query_id);
  }

  /// An event (JSON) to every live kan.on subscription in this browser.
  void Send(const std::string &json) {
    for (auto &[id, callback] : subscribers_) callback->Success(json);
  }

 private:
  __weak KanBrowser *owner_;
  std::map<int64_t, CefRefPtr<Callback>> subscribers_;
};

KanDownload *Snapshot(CefRefPtr<CefDownloadItem> item, const CefString &suggested_name) {
  KanDownload *download = [[KanDownload alloc] init];
  download.identifier = item->GetId();
  download.url = ToNS(item->GetURL());
  download.suggestedName = ToNS(suggested_name.empty() ? item->GetSuggestedFileName() : suggested_name);
  download.path = ToNS(item->GetFullPath());
  download.state = item->IsComplete()      ? KanDownloadStateComplete
                   : item->IsCanceled()    ? KanDownloadStateCanceled
                   : item->IsInterrupted() ? KanDownloadStateInterrupted
                                           : KanDownloadStateInProgress;
  download.receivedBytes = item->GetReceivedBytes();
  download.totalBytes = item->GetTotalBytes() > 0 ? item->GetTotalBytes() : -1;
  return download;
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
  void OnRegisterCustomSchemes(CefRawPtr<CefSchemeRegistrar> registrar) override {
    kan::RegisterPluginScheme(registrar);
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
                  public CefRequestHandler,
                  public CefDownloadHandler,
                  public CefPermissionHandler {
 public:
  explicit KanClient(KanBrowser *owner)
      : owner_(owner), router_(CefMessageRouterBrowserSide::Create(kan::PluginRouterConfig())), calls_(owner) {
    router_->AddHandler(&calls_, false);
  }
  ~KanClient() override { router_->RemoveHandler(&calls_); }

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }

  // Only the microphone alone, and only for the page itself: a frame from
  // another site is refused, as are the camera and the screen. Returning
  // false is CEF's default, which refuses (Alloy).
  bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                      const CefString &requesting_origin, uint32_t requested_permissions,
                                      CefRefPtr<CefMediaAccessCallback> callback) override {
    if (requested_permissions != CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) return false;
    NSString *site = WebSite(requesting_origin);
    if (!site || ![site isEqualToString:WebSite(browser->GetMainFrame()->GetURL())]) return false;
    return [owner_ microphoneRequestedBy:site callback:callback];
  }

  // kan.call from plugin pages (the message router's renderer side is in
  // KanHelper).
  bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                CefProcessId source_process,
                                CefRefPtr<CefProcessMessage> message) override {
    // KanHelper reports the renderer's pid when a main frame's page starts.
    if (message->GetName() == "kan.pid") {
      if (frame && frame->IsMain()) [owner_ setProcessID:message->GetArgumentList()->GetInt(0)];
      return true;
    }
    return router_->OnProcessMessageReceived(browser, frame, source_process, message);
  }
  bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefRequest> request, bool user_gesture, bool is_redirect) override {
    // A frame's opener is the page it is in: the frame itself for the main
    // frame, the main frame for an iframe.
    std::string opener = frame->IsMain() ? frame->GetURL().ToString() : browser->GetMainFrame()->GetURL().ToString();
    std::string target = request->GetURL();
    if (IsPluginURL(target) && !MayOpenPlugin(opener, request->GetTransitionType(), is_redirect)) {
      return true;
    }
    // The side panel stays a plugin page: a link out of it opens a tab.
    KanBrowser *owner = owner_;
    if (owner.opensLinksInNewTab && frame->IsMain() && IsPluginURL(opener) && !IsPluginURL(target)) {
      [owner.delegate browser:owner wantsNewTabWithURL:ToNS(target) foreground:YES];
      return true;
    }
    router_->OnBeforeBrowse(browser, frame);
    return false;
  }

  void SendPluginEvent(const std::string &json) { calls_.Send(json); }

  // Downloads: Kan decides where each goes (KanDownloadDelegate). Without a
  // path the callback is dropped unrun, which cancels the download.
  bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
                        const CefString &suggested_name,
                        CefRefPtr<CefBeforeDownloadCallback> callback) override {
    KanBrowser *owner = owner_;
    id<KanDownloadDelegate> delegate = g_downloadDelegate;
    if (!owner || !delegate) return false;
    NSString *path = [delegate browser:owner pathForDownload:Snapshot(download_item, suggested_name)];
    if (path) callback->Continue(path.UTF8String, false);
    return true;
  }
  void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
                         CefRefPtr<CefDownloadItemCallback> callback) override {
    KanBrowser *owner = owner_;
    if (owner) [g_downloadDelegate browser:owner downloadDidUpdate:Snapshot(download_item, CefString())];
  }

  // Renderer process lifecycle. Chromium already isolates tabs in separate
  // processes; deciding what the user and agents see afterwards is up to Kan.
  void OnMediaAccessChange(CefRefPtr<CefBrowser> browser, bool has_video_access,
                           bool has_audio_access) override {
    [owner_ setCapturingMedia:has_video_access || has_audio_access];
  }

  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status,
                                 int error_code, const CefString &error_string) override {
    router_->OnRenderProcessTerminated(browser);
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
    router_->OnBeforeClose(browser);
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
    OpenInNewTab(frame, target_url, disposition);
    return true;
  }
  // A plain link clicked with ⌘, ⌘⇧, ⇧ or the middle button: CEF asks here
  // first and, left alone, would open it in this tab. As in Chrome it
  // becomes a new tab (⇧ asks for a window; Kan has one, so a tab).
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        const CefString &target_url, WindowOpenDisposition disposition,
                        bool user_gesture) override {
    if (disposition != CEF_WOD_NEW_FOREGROUND_TAB && disposition != CEF_WOD_NEW_BACKGROUND_TAB &&
        disposition != CEF_WOD_NEW_WINDOW) {
      return false;
    }
    OpenInNewTab(frame, target_url, disposition);
    return true;
  }
  /// A link or script asked for a new tab: hand it to Kan, unless it is a
  /// web page reaching for a plugin page (see MayOpenPlugin).
  void OpenInNewTab(CefRefPtr<CefFrame> frame, const CefString &url, WindowOpenDisposition disposition) {
    if (IsPluginURL(url) && !IsPluginURL(frame->GetURL())) return;
    KanBrowser *owner = owner_;
    [owner.delegate browser:owner
         wantsNewTabWithURL:ToNS(url)
                 foreground:disposition != CEF_WOD_NEW_BACKGROUND_TAB];
  }
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const CefString &url) override {
    if (!frame->IsMain()) return;
    // The display URL keeps prefixes the frame URL drops, e.g. view-source:.
    CefRefPtr<CefNavigationEntry> entry = browser->GetHost()->GetVisibleNavigationEntry();
    CefString display = entry ? entry->GetDisplayURL() : CefString();
    [owner_ updateURL:ToNS(display.empty() ? url : display)
           transition:entry ? (uint32_t)entry->GetTransitionType() : 0];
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
  void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                   TransitionType transition_type) override {
    if (!frame->IsMain()) return;
    [owner_ failInPageCalls];
    [owner_ settleMicrophone:NO];  // the page that asked is gone
  }
  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode error,
                   const CefString &error_text, const CefString &failed_url) override {
    // An error page took the page's place, without OnLoadStart. A download
    // or a stopped load (aborted) leaves the page there.
    if (frame->IsMain() && error != ERR_ABORTED) [owner_ settleMicrophone:NO];
  }
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool isLoading, bool canGoBack,
                            bool canGoForward) override {
    [owner_ updateLoading:isLoading back:canGoBack forward:canGoForward];
  }

 private:
  __weak KanBrowser *owner_;
  CefRefPtr<CefMessageRouterBrowserSide> router_;
  KanPluginCallHandler calls_;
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
  void OnDevToolsEvent(CefRefPtr<CefBrowser> browser, const CefString &method, const void *params,
                       size_t params_size) override {
    NSString *json = params ? [[NSString alloc] initWithBytes:params
                                                       length:params_size
                                                     encoding:NSUTF8StringEncoding]
                            : @"{}";
    [owner_ devToolsEvent:ToNS(method) json:json ?: @"{}"];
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

+ (void)setPluginResolver:(KanPluginResolver)resolver {
  g_pluginResolver = [resolver copy];
}

+ (void)setDownloadDelegate:(id<KanDownloadDelegate>)delegate {
  g_downloadDelegate = delegate;
}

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
  CefRegisterSchemeHandlerFactory("kan", "", new KanPluginSchemeFactory());
  // Fallback pump, as cefclient's external pump does. Common modes keep CEF
  // running during menu tracking, live resize and a pending quit.
  NSTimer *pump = [NSTimer timerWithTimeInterval:1.0 / 30
                                         repeats:YES
                                           block:^(NSTimer *timer) { DoWork(); }];
  [NSRunLoop.mainRunLoop addTimer:pump forMode:NSRunLoopCommonModes];
  return YES;
}

+ (NSInteger)liveBrowserCount {
  return g_live;
}

+ (NSArray<KanBrowser *> *)liveBrowsers {
  return g_browsers.allObjects;
}

+ (void)shutdown {
  // Browsers finish closing through blocks queued on the main queue (see
  // DoClose), so run the main run loop while waiting, not just sleep.
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
  while (g_live > 0 && deadline.timeIntervalSinceNow > 0) {
    DoWork();
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
  }
  if (g_live > 0) {
    // CefShutdown CHECK-fails with live browsers; skipping it only skips
    // cleanup, while calling it would crash the app on quit.
    NSLog(@"[kan] %d browser(s) still open after 3s; exiting without CefShutdown", g_live);
    return;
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
  BOOL creating_;    // CreateBrowser called, OnAfterCreated not yet
  BOOL discarding_;  // CloseBrowser called by discard
  BOOL closed_;      // close requested; never (re)create the browser
  NSString *pendingURL_;
  int nextMessageId_;
  NSMutableDictionary<NSNumber *, KanDevToolsCompletion> *pending_;
  // Calls that run in the page's JavaScript context (Runtime.*); a new load
  // destroys that context and Chromium never answers them.
  NSMutableSet<NSNumber *> *inPage_;
  // DevTools calls made while the tab had no browser (deferred, discarded or
  // still being created): {method, params, timeout, completion}.
  NSMutableArray<NSDictionary *> *queued_;
  NSString *_faviconURL;
  CefRefPtr<CefUnresponsiveProcessCallback> unresponsive_;
  // Answers microphoneRequest. One at a time: Chromium holds a tab's next
  // request back until this one is answered.
  CefRefPtr<CefMediaAccessCallback> microphoneCallback_;
}

- (instancetype)initWithParent:(NSView *)parent url:(NSString *)url {
  return [self initWithParent:parent url:url title:nil deferred:NO];
}

- (instancetype)initWithParent:(NSView *)parent
                           url:(NSString *)url
                         title:(NSString *)title
                      deferred:(BOOL)deferred {
  self = [super init];
  if (!self) return nil;
  parent_ = parent;
  _url = [url copy];
  _title = [title copy] ?: @"";
  pending_ = [NSMutableDictionary dictionary];
  inPage_ = [NSMutableSet set];
  queued_ = [NSMutableArray array];
  client_ = new KanClient(self);
  if (!deferred) [self ensureLoaded];
  return self;
}

- (BOOL)loaded {
  return (browser_ != nullptr && !discarding_) || creating_;
}

/// Create the CEF browser for the current URL if there is none yet.
- (void)ensureLoaded {
  if (browser_ || creating_ || closed_) return;
  creating_ = YES;
  discarding_ = NO;
  _loading = YES;
  CefWindowInfo info;
  NSSize size = parent_.bounds.size;
  info.SetAsChild((__bridge CefWindowHandle)parent_,
                  CefRect(0, 0, (int)size.width, (int)size.height));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings browserSettings;
  NSString *url = pendingURL_ ?: _url;
  pendingURL_ = nil;
  CefBrowserHost::CreateBrowser(info, client_, url.UTF8String, browserSettings, nullptr, nullptr);
  // Calls queued while unloaded run once the page has loaded; this bounds the
  // wait for pages that never finish.
  __weak KanBrowser *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    KanBrowser *strongSelf = weakSelf;
    if (!strongSelf) return;
    if (strongSelf->browser_) [strongSelf drainQueued];
    else [strongSelf failQueued:@"tab did not load within 15s"];
  });
}

- (void)drainQueued {
  if (!browser_ || queued_.count == 0) return;
  NSArray<NSDictionary *> *queued = [queued_ copy];
  [queued_ removeAllObjects];
  for (NSDictionary *call in queued) {
    [self devToolsMethod:call[@"method"]
                  params:call[@"params"] == NSNull.null ? nil : call[@"params"]
                 timeout:[call[@"timeout"] doubleValue]
              completion:call[@"completion"]];
  }
}

- (void)failQueued:(NSString *)message {
  NSArray<NSDictionary *> *queued = [queued_ copy];
  [queued_ removeAllObjects];
  for (NSDictionary *call in queued) ((KanDevToolsCompletion)call[@"completion"])(NO, ErrorJSON(message));
}

- (BOOL)discard {
  if (!browser_ || !hidden_ || discarding_) return NO;
  discarding_ = YES;
  browser_->GetHost()->CloseBrowser(true);
  return YES;
}

- (NSView *)view {
  return browser_ ? (__bridge NSView *)browser_->GetHost()->GetWindowHandle() : nil;
}

- (void)moveToParent:(NSView *)parent {
  parent_ = parent;
  NSView *view = [self view];
  if (!view) return;
  if (browser_) browser_->GetHost()->NotifyMoveOrResizeStarted();
  [view removeFromSuperview];
  view.frame = parent.bounds;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [parent addSubview:view];
  if (browser_) {
    // The new window may be on a screen of another scale.
    browser_->GetHost()->WasResized();
    browser_->GetHost()->NotifyScreenInfoChanged();
  }
}

- (void)didCreate:(CefRefPtr<CefBrowser>)browser {
  browser_ = browser;
  creating_ = NO;
  [g_browsers addObject:self];
  if (closed_) {  // the tab was closed while its browser was being created
    browser->GetHost()->CloseBrowser(true);
    return;
  }
  _identifier = browser->GetIdentifier();
  devtoolsRegistration_ =
      browser->GetHost()->AddDevToolsMessageObserver(new KanDevToolsObserver(self));
  NSView *view = [self view];
  // Moved to another window while being created: CEF made it in the old one.
  if (parent_ && view.superview != parent_) {
    [view removeFromSuperview];
    [parent_ addSubview:view];
  }
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  view.frame = parent_.bounds;
  view.hidden = hidden_;
  if (pendingURL_) {
    [self loadURL:pendingURL_];
    pendingURL_ = nil;
  }
  [self.delegate browserDidChangeState:self];
}

- (void)didClose {
  [g_browsers removeObject:self];
  _processID = 0;
  devtoolsRegistration_ = nullptr;
  browser_ = nullptr;
  unresponsive_ = nullptr;
  [self settleMicrophone:NO];
  NSString *error = ErrorJSON(discarding_ ? @"tab was discarded" : @"tab closed");
  for (KanDevToolsCompletion completion in pending_.allValues) completion(NO, error);
  [pending_ removeAllObjects];
  [inPage_ removeAllObjects];
  if (discarding_) {
    discarding_ = NO;
    _loading = NO;
    _canGoBack = NO;
    _canGoForward = NO;
    if (_pageState != KanPageStateOK) [self setPageState:KanPageStateOK reason:nil];
    [self.delegate browserDidChangeState:self];
    if (queued_.count) [self ensureLoaded];  // an agent asked for it meanwhile
  }
}

- (void)setPageState:(KanPageState)state reason:(NSString *)reason {
  if (_pageState == state && [reason isEqualToString:_crashReason ?: @""]) return;
  _pageState = state;
  _crashReason = [reason copy];
  if ([self.delegate respondsToSelector:@selector(browserDidChangePageState:)])
    [self.delegate browserDidChangePageState:self];
}

- (void)setProcessID:(pid_t)pid {
  _processID = pid;
}

- (void)renderProcessTerminated:(NSString *)reason {
  _processID = 0;
  unresponsive_ = nullptr;
  [self settleMicrophone:NO];
  [self setPageState:KanPageStateCrashed reason:reason];
  // Nothing will ever answer calls that were waiting on the dead renderer.
  NSDictionary<NSNumber *, KanDevToolsCompletion> *pending = [pending_ copy];
  [pending_ removeAllObjects];
  [inPage_ removeAllObjects];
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

// MARK: Microphone

- (BOOL)microphoneRequestedBy:(NSString *)site callback:(CefRefPtr<CefMediaAccessCallback>)callback {
  id<KanBrowserDelegate> delegate = self.delegate;
  if (![delegate respondsToSelector:@selector(browserMayUseMicrophone:)] ||
      ![delegate browserMayUseMicrophone:self]) {
    return NO;
  }
  KanPermission permission = self.microphonePermission;
  if (permission == KanPermissionAllow) {
    callback->Continue(CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE);
  } else if (permission == KanPermissionBlock) {
    callback->Cancel();
  } else {
    [self settleMicrophone:NO];
    microphoneCallback_ = callback;
    _microphoneRequest = [site copy];
    [delegate browserDidChangeState:self];
  }
  return YES;
}

/// Answer the waiting request, if there is one.
- (void)settleMicrophone:(BOOL)allowed {
  if (!_microphoneRequest) return;
  _microphoneRequest = nil;
  CefRefPtr<CefMediaAccessCallback> callback = microphoneCallback_;
  microphoneCallback_ = nullptr;
  if (allowed) callback->Continue(CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE);
  else callback->Cancel();
  [self.delegate browserDidChangeState:self];
}

- (void)answerMicrophone:(KanPermission)answer {
  if (!_microphoneRequest) return;
  // Only the page that asked: not one that took its place meanwhile.
  if (answer == KanPermissionAsk || ![_microphoneRequest isEqualToString:self.microphoneSite]) {
    [self settleMicrophone:NO];
  } else {
    self.microphonePermission = answer;  // settles this request too
  }
}

- (NSString *)microphoneSite {
  return browser_ ? WebSite(browser_->GetMainFrame()->GetURL()) : nil;
}

- (KanPermission)microphonePermission {
  NSString *site = self.microphoneSite;
  if (!site) return KanPermissionAsk;
  CefString url(site.UTF8String);
  switch (browser_->GetHost()->GetRequestContext()->GetContentSetting(
      url, url, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC)) {
    case CEF_CONTENT_SETTING_VALUE_ALLOW: return KanPermissionAllow;
    case CEF_CONTENT_SETTING_VALUE_BLOCK: return KanPermissionBlock;
    default: return KanPermissionAsk;
  }
}

- (void)setMicrophonePermission:(KanPermission)permission {
  NSString *site = self.microphoneSite;
  if (!site) return;
  CefString url(site.UTF8String);
  browser_->GetHost()->GetRequestContext()->SetContentSetting(
      url, url, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC,
      permission == KanPermissionAllow   ? CEF_CONTENT_SETTING_VALUE_ALLOW
      : permission == KanPermissionBlock ? CEF_CONTENT_SETTING_VALUE_BLOCK
                                         : CEF_CONTENT_SETTING_VALUE_DEFAULT);
  // The site has its answer: so have its pages waiting in any tab.
  if (permission != KanPermissionAsk) {
    for (KanBrowser *browser in g_browsers.allObjects) {
      if ([browser.microphoneRequest isEqualToString:site]) {
        [browser settleMicrophone:permission == KanPermissionAllow];
      }
    }
  }
  [self.delegate browserDidChangeState:self];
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
  if (![url isEqualToString:_faviconURL ?: @""]) return;  // result for an earlier page
  _favicon = image;
  if ([self.delegate respondsToSelector:@selector(browser:didChangeFavicon:)])
    [self.delegate browser:self didChangeFavicon:image];
}

- (void)updateURL:(NSString *)url transition:(uint32_t)transition {
  // Drop the old site's icon when the host changes; the new page reports its own.
  if (![[NSURL URLWithString:url].host ?: @"" isEqualToString:[NSURL URLWithString:_url].host ?: @""] && _favicon) {
    _favicon = nil;
    _faviconURL = nil;
    if ([self.delegate respondsToSelector:@selector(browser:didChangeFavicon:)])
      [self.delegate browser:self didChangeFavicon:nil];
  }
  _url = [url copy];
  id<KanBrowserDelegate> delegate = self.delegate;
  if ([delegate respondsToSelector:@selector(browser:didNavigateTo:transition:)]) {
    [delegate browser:self didNavigateTo:_url transition:transition];
  }
  [delegate browserDidChangeState:self];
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
  if (!loading) [self drainQueued];
}

- (void)setHidden:(BOOL)hidden {
  hidden_ = hidden;
  if (!hidden) [self ensureLoaded];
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
    if (!creating_) {
      _url = [url copy];
      [self ensureLoaded];
    }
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
  else [self ensureLoaded];
}
- (void)reloadIgnoringCache {
  if (browser_) browser_->ReloadIgnoreCache();
  else [self ensureLoaded];
}
static cef_zoom_command_t ToCefZoom(KanZoom command) {
  switch (command) {
    case KanZoomIn: return CEF_ZOOM_COMMAND_IN;
    case KanZoomOut: return CEF_ZOOM_COMMAND_OUT;
    default: return CEF_ZOOM_COMMAND_RESET;
  }
}

- (void)zoom:(KanZoom)command {
  if (browser_) browser_->GetHost()->Zoom(ToCefZoom(command));
}

- (BOOL)canZoom:(KanZoom)command {
  return browser_ && browser_->GetHost()->CanZoom(ToCefZoom(command));
}

- (NSInteger)zoomPercent {
  if (!browser_) return 100;
  // Chromium zoom levels are logarithmic: factor = 1.2 ^ level.
  return (NSInteger)lround(pow(1.2, browser_->GetHost()->GetZoomLevel()) * 100);
}

- (BOOL)zoomIsDefault {
  if (!browser_) return YES;
  CefRefPtr<CefBrowserHost> host = browser_->GetHost();
  return fabs(host->GetZoomLevel() - host->GetDefaultZoomLevel()) < 0.001;
}

- (void)stop {
  if (browser_) browser_->StopLoad();
}

- (void)sendPluginEvent:(NSString *)json {
  client_->SendPluginEvent(json.UTF8String);
}

- (void)close {
  closed_ = YES;
  [self failQueued:@"tab closed"];
  if (browser_) browser_->GetHost()->CloseBrowser(true);
  // If the browser is still being created, didCreate closes it.
}

- (void)devToolsMethod:(NSString *)method
                params:(NSString *)paramsJSON
               timeout:(NSTimeInterval)timeout
            completion:(KanDevToolsCompletion)completion {
  if (!browser_) {
    // Not loaded (deferred or discarded): load it in the background and run
    // the call once the page has loaded.
    if (closed_) {
      completion(NO, ErrorJSON(@"tab closed"));
      return;
    }
    [queued_ addObject:@{
      @"method" : method,
      @"params" : paramsJSON ?: (id)NSNull.null,
      @"timeout" : @(timeout),
      @"completion" : [completion copy],
    }];
    if (!discarding_) [self ensureLoaded];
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
  if ([method hasPrefix:@"Runtime."]) [inPage_ addObject:@(messageId)];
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
  [inPage_ removeObject:@(messageId)];
  completion(NO, ErrorJSON([NSString stringWithFormat:@"timed out after %gs", timeout]));
}

- (void)devToolsEvent:(NSString *)method json:(NSString *)json {
  id<KanBrowserDelegate> delegate = self.delegate;
  if ([delegate respondsToSelector:@selector(browser:devToolsEvent:params:)]) {
    [delegate browser:self devToolsEvent:method params:json];
  }
}

/// The main frame started loading a new document (navigation or reload):
/// calls still running in the old page would never answer, so fail them now.
/// Loads inside the page (iframes, images) leave them alone.
- (void)failInPageCalls {
  for (NSNumber *messageId in [inPage_ copy]) {
    KanDevToolsCompletion completion = pending_[messageId];
    [pending_ removeObjectForKey:messageId];
    if (completion) completion(NO, ErrorJSON(@"the page reloaded or navigated during the call; try again"));
  }
  [inPage_ removeAllObjects];
}

- (void)devToolsResult:(int)messageId success:(BOOL)success json:(NSString *)json {
  [inPage_ removeObject:@(messageId)];
  KanDevToolsCompletion completion = pending_[@(messageId)];
  if (!completion) return;
  [pending_ removeObjectForKey:@(messageId)];
  completion(success, json);
}

@end
