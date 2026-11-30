// A terminal (xterm.js in a WKWebView) running one command under a pty.
// The command starts once the terminal knows its size. When it exits, Return
// starts it again.

@interface AgentTerminalView : NSView
// environmentProvider is asked each time the command starts, so a restart
// picks up a server port that was not ready, or changed, before.
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory environmentProvider:(NSDictionary<NSString*, NSString*>*(^)(void))environmentProvider;
@property (nonatomic, readonly, getter = isRunning) BOOL running;
- (void)focus;
// Types text into the agent as a paste. Text sent before the agent has
// started waits for it.
- (void)pasteText:(NSString*)text;
- (void)terminate;
@end
