// A terminal (xterm.js in a WKWebView) running one command under a pty.
// The command starts once the terminal knows its size. When it exits, Return
// starts it again.

@interface AgentTerminalView : NSView
// environmentProvider is asked each time the command starts, so a restart
// picks up a server port that was not ready, or changed, before.
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory environmentProvider:(NSDictionary<NSString*, NSString*>*(^)(void))environmentProvider;
@property (nonatomic, readonly, getter = isRunning) BOOL running;
// Names the command in messages (it has exited, it could not start).
// Defaults to the command.
@property (nonatomic, copy) NSString* displayName;
// Called when the agent rings the bell, posts a terminal notification
// (OSC 9 or OSC 777) or exits. The message may be empty.
@property (nonatomic, copy) void(^attentionHandler)(NSString* message);
// Called when the program sets the terminal title (OSC 0 or 2).
@property (nonatomic, copy) void(^titleHandler)(NSString* title);
- (void)focus;
// Types text into the agent as a paste. Text sent before the agent has
// started waits for it.
- (void)pasteText:(NSString*)text;
- (void)terminate;
@end
