// Claude Code IDE transport for one project window.
//
// Claude Code discovers editors through lock files in <claude dir>/ide/<port>.lock
// and talks MCP (JSON-RPC 2.0) to them over a local WebSocket, authenticated by
// the X-Claude-Code-Ide-Authorization header. The protocol is not documented by
// Anthropic; this follows what the 2.1.x CLI does and may need to follow changes.

@class AgentEditorContext;

@interface ClaudeIDEServer : NSObject
- (instancetype)initWithContext:(AgentEditorContext*)context lockDirectory:(NSString*)lockDirectory;
- (void)start;
- (void)stop; // removes the lock file, drops clients and dismisses pending diffs

// The local port once the lock file is written, 0 before.
@property (nonatomic, readonly) uint16_t port;

// Called when the agent proposes an edit, before its diff is shown.
@property (nonatomic, copy) void(^diffHandler)(void);

// Removes lock files left behind by TextMate processes that are gone.
+ (void)removeStaleLockFilesInDirectory:(NSString*)lockDirectory;
@end
