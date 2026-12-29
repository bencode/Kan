#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// NSApplication subclass that satisfies CEF's CefAppProtocol.
/// Must be the app's principal class.
///
/// terminate: is deferred, as in CEF's cefclient: Cmd+Q arrives inside
/// sendEvent:, where CEF postpones closing browsers, so quitting there cannot
/// finish. Until readyToTerminate is set, terminate: returns at once and asks
/// the delegate (applicationRequestQuit:, called on the next run loop turn) to
/// close the browsers and call terminate: again when they are gone.
@interface KanApplication : NSApplication
@property(nonatomic) BOOL readyToTerminate;
@end

@protocol KanApplicationDelegate <NSApplicationDelegate>
- (void)applicationRequestQuit:(NSApplication *)application;
@end

@class KanBrowser;

/// Page zoom steps, as Chrome's Zoom In / Zoom Out / Actual Size.
typedef NS_ENUM(NSInteger, KanZoom) {
  KanZoomOut = -1,
  KanZoomReset = 0,
  KanZoomIn = 1,
};

/// What a site may do with the microphone.
typedef NS_ENUM(NSInteger, KanPermission) {
  KanPermissionAsk,
  KanPermissionAllow,
  KanPermissionBlock,
};

typedef NS_ENUM(NSInteger, KanPageState) {
  KanPageStateOK,
  /// The renderer process died; see crashReason. Reloading recovers.
  KanPageStateCrashed,
  /// The renderer stopped handling input for 15 s. Wait or terminate.
  KanPageStateUnresponsive,
};

@protocol KanBrowserDelegate <NSObject>
- (void)browserDidChangeState:(KanBrowser *)browser;
/// A page asked for a new tab or window (target=_blank, window.open, cmd+click).
- (void)browser:(KanBrowser *)browser wantsNewTabWithURL:(NSString *)url foreground:(BOOL)foreground;
@optional
/// The page's favicon was downloaded (nil when the page has none).
- (void)browser:(KanBrowser *)browser didChangeFavicon:(nullable NSImage *)favicon;
/// pageState changed (crashed, unresponsive, or recovered).
- (void)browserDidChangePageState:(KanBrowser *)browser;
/// A CDP event from this browser's page (enabled domains and bindings added
/// with devToolsMethod), with its params as JSON.
- (void)browser:(KanBrowser *)browser devToolsEvent:(NSString *)method params:(NSString *)json;
/// The main frame now shows `url` (a navigation committed, including
/// same-document ones). `transition` is Chromium's page transition: core
/// type in the low byte (link, typed, reload…), qualifier flags above.
- (void)browser:(KanBrowser *)browser didNavigateTo:(NSString *)url transition:(uint32_t)transition;
/// The page closed itself (window.close()): the browser is gone.
- (void)browserDidCloseItself:(KanBrowser *)browser;
/// Whether this browser's page may use the microphone, or ask for it (see
/// microphoneRequest). Without this method it may not.
- (BOOL)browserMayUseMicrophone:(KanBrowser *)browser;
/// A plugin page (kan://<plugin>/…, main frame) called `kan.call`. `request`
/// is the JSON `{"method": …, "params": {…}}`; reply exactly once with the
/// result as JSON, or success NO and an error message.
- (void)browser:(KanBrowser *)browser
     pluginCall:(NSString *)request
           from:(NSString *)plugin
          reply:(void (^)(BOOL success, NSString *result))reply;
@end

/// Where kan://<plugin>/<path> comes from: the file to serve (found YES), or
/// a message saying why there is none (found NO). Called on CEF's IO thread.
typedef NSString *_Nonnull (^KanPluginResolver)(NSString *plugin, NSString *path, BOOL *found);

typedef NS_ENUM(NSInteger, KanDownloadState) {
  KanDownloadStateInProgress,
  KanDownloadStateComplete,
  KanDownloadStateCanceled,
  /// Stopped by an error (network, disk); CEF does not resume it.
  KanDownloadStateInterrupted,
};

/// A download as CEF last reported it: a snapshot, made anew for every report.
@interface KanDownload : NSObject
/// CEF's download id, the same in every report of one download.
@property(nonatomic, readonly) uint32_t identifier;
@property(nonatomic, readonly, copy) NSString *url;
/// The name the server or page suggests (Content-Disposition, a[download]).
@property(nonatomic, readonly, copy) NSString *suggestedName;
/// Where it is saved; empty until a path was chosen.
@property(nonatomic, readonly, copy) NSString *path;
@property(nonatomic, readonly) KanDownloadState state;
@property(nonatomic, readonly) int64_t receivedBytes;
/// -1 when the server does not say.
@property(nonatomic, readonly) int64_t totalBytes;
@end

/// Where downloads go and what becomes of them, for every browser. Called on
/// the main thread.
@protocol KanDownloadDelegate <NSObject>
/// A download from `browser`'s page is about to start: the file to save it
/// to, or nil to cancel it.
- (nullable NSString *)browser:(KanBrowser *)browser pathForDownload:(KanDownload *)download;
/// Its progress or state changed.
- (void)browser:(KanBrowser *)browser downloadDidUpdate:(KanDownload *)download;
@end

@interface KanCEF : NSObject
/// Set before start: serves kan:// URLs (Kan plugins).
+ (void)setPluginResolver:(KanPluginResolver)resolver;
/// Without one, CEF (Alloy) cancels every download.
+ (void)setDownloadDelegate:(nullable id<KanDownloadDelegate>)delegate;
+ (BOOL)startWithRemoteDebuggingPort:(int)port cachePath:(NSString *)cachePath;
/// Number of CEF browsers that exist (created and not yet closed).
+ (NSInteger)liveBrowserCount;
/// Every browser that currently has a CEF browser: tabs, side panels,
/// DevTools and plugin backgrounds.
+ (NSArray<KanBrowser *> *)liveBrowsers;
/// Call after every browser has closed; skips CefShutdown (which would
/// CHECK-fail) if some are still alive.
+ (void)shutdown;
@end

typedef void (^KanDevToolsCompletion)(BOOL success, NSString *json);

/// One CEF browser (one tab), rendered as a child view of `parent`.
@interface KanBrowser : NSObject
@property(nonatomic, weak, nullable) id<KanBrowserDelegate> delegate;
/// CEF browser id; 0 until the browser has been created.
@property(nonatomic, readonly) NSInteger identifier;
@property(nonatomic, readonly, copy) NSString *url;
@property(nonatomic, readonly, copy) NSString *title;
@property(nonatomic, readonly) BOOL loading;
@property(nonatomic, readonly) BOOL canGoBack;
@property(nonatomic, readonly) BOOL canGoForward;
@property(nonatomic, readonly, nullable) NSImage *favicon;
@property(nonatomic, readonly) KanPageState pageState;
/// crashed | killed | oom | launch-failed | integrity-failure | abnormal
@property(nonatomic, readonly, copy, nullable) NSString *crashReason;
/// The renderer process the page runs in, as reported when it started;
/// 0 when unknown (no browser, no page yet, or the process died).
@property(nonatomic, readonly) pid_t processID;

/// Starts loading immediately.
- (instancetype)initWithParent:(NSView *)parent url:(NSString *)url;
/// With deferred:YES no renderer is started until the tab is shown, navigated
/// or used by an agent; until then only url and title are known.
- (instancetype)initWithParent:(NSView *)parent
                           url:(NSString *)url
                         title:(nullable NSString *)title
                      deferred:(BOOL)deferred;

/// Whether a CEF browser (and so a renderer process) exists for this tab.
@property(nonatomic, readonly) BOOL loaded;
/// Close the CEF browser to free its renderer, keeping url, title and favicon.
/// The page loads again when the tab is shown or used. Back/forward history
/// is lost. Returns NO for a visible or not-loaded tab.
- (BOOL)discard;
- (void)setHidden:(BOOL)hidden;
- (void)focus;
- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
/// Reload bypassing the cache (Force Reload, Shift+Cmd+R).
- (void)reloadIgnoringCache;
- (void)stop;

/// Zoom to Chrome's next or previous preset, or back to the default. Zoom is
/// per site: Chromium applies it to every tab on the same host and remembers it.
- (void)zoom:(KanZoom)command;
- (BOOL)canZoom:(KanZoom)command;
/// The page's zoom in percent, as Chrome shows it (100 when not loaded).
@property(nonatomic, readonly) NSInteger zoomPercent;
/// Whether the page is at the default zoom.
@property(nonatomic, readonly) BOOL zoomIsDefault;

/// Whether the page is using the camera or microphone (a call, a recording).
@property(nonatomic, readonly) BOOL capturingMedia;
/// The site (`https://host[:port]`) whose page waits to hear whether it may
/// use the microphone; nil when none does. The delegate hears of a change
/// through browserDidChangeState:. Leaving the page withdraws it.
@property(nonatomic, readonly, copy, nullable) NSString *microphoneRequest;
/// The shown page's site, as in microphoneRequest; nil without a web page.
@property(nonatomic, readonly, nullable) NSString *microphoneSite;
/// What microphoneSite may do with the microphone, kept by Chromium in the
/// profile. Ask when there is no site.
@property(nonatomic, readonly) KanPermission microphonePermission;
/// Decide for `site`. While this page waits for an answer about that site,
/// it gets it, and Ask only refuses this once; otherwise Ask forgets the
/// site's answer. The delegate always hears browserDidChangeState:.
- (void)setMicrophonePermission:(KanPermission)permission forSite:(NSString *)site;
/// The CEF view showing the page, once the browser exists.
@property(nonatomic, readonly, nullable) NSView *view;
- (void)close;
/// Show the page in another view, such as another window's page area, as
/// it is: no reload. A browser not created yet is created there when shown;
/// one being created moves there once it is.
- (void)moveToParent:(NSView *)parent;

/// For a browser that must stay a plugin page (the side panel): a link out
/// of it to a web page opens in a new tab instead.
@property(nonatomic) BOOL opensLinksInNewTab;
/// Deliver an event (JSON `{"event": …, "data": …}`) to the plugin page's
/// `kan.on` handlers; nothing happens if the page has none.
- (void)sendPluginEvent:(NSString *)json;

/// For an unresponsive page: end its renderer process (the tab becomes
/// crashed with reason "killed"). Returns NO if the page is not unresponsive.
- (BOOL)terminateUnresponsive;
/// For an unresponsive page: keep waiting and restart the 15 s hang timer.
- (void)keepWaiting;

/// Run a Chrome DevTools Protocol method on this tab. `paramsJSON` is a JSON
/// object or nil. Completion receives the CDP `result` (or `error`) object as
/// JSON, on the main thread. It always runs exactly once: on the result, after
/// `timeout` seconds, or as soon as the tab's renderer process dies.
- (void)devToolsMethod:(NSString *)method
                params:(nullable NSString *)paramsJSON
               timeout:(NSTimeInterval)timeout
            completion:(KanDevToolsCompletion)completion;
@end

NS_ASSUME_NONNULL_END
