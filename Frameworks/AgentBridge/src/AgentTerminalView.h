// A terminal (xterm.js in a WKWebView) running one command under a pty.
// The command starts once the terminal knows its size. When it exits, Return
// starts it again.

@interface AgentTerminalView : NSView
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory environment:(NSDictionary<NSString*, NSString*>*)environment;
@property (nonatomic, readonly, getter = isRunning) BOOL running;
- (void)focus;
- (void)terminate;
@end
