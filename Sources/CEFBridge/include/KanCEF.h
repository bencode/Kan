#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// NSApplication subclass that satisfies CEF's CefAppProtocol.
/// Must be the app's principal class.
@interface KanApplication : NSApplication
@end

@class KanBrowser;

@protocol KanBrowserDelegate <NSObject>
- (void)browserDidChangeState:(KanBrowser *)browser;
/// A page asked for a new tab or window (target=_blank, window.open, cmd+click).
- (void)browser:(KanBrowser *)browser wantsNewTabWithURL:(NSString *)url foreground:(BOOL)foreground;
@end

@interface KanCEF : NSObject
+ (BOOL)startWithRemoteDebuggingPort:(int)port cachePath:(NSString *)cachePath;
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

- (instancetype)initWithParent:(NSView *)parent url:(NSString *)url;
- (void)setHidden:(BOOL)hidden;
- (void)focus;
- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)stop;
- (void)showDevTools;
- (void)close;

/// Run a Chrome DevTools Protocol method on this tab. `paramsJSON` is a JSON
/// object or nil. Completion receives the CDP `result` (or `error`) object as
/// JSON, on the main thread.
- (void)devToolsMethod:(NSString *)method
                params:(nullable NSString *)paramsJSON
            completion:(KanDevToolsCompletion)completion;
@end

NS_ASSUME_NONNULL_END
