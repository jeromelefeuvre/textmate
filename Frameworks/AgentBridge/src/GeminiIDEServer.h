// Gemini CLI IDE companion for one project window, following Gemini CLI's
// "IDE companion" specification: MCP over local HTTP (POST /mcp, with a GET
// /mcp event stream for notifications), discovered through
// $TMPDIR/gemini-ide-<uid>/gemini-ide-server-<pid>-<port>.json and the
// GEMINI_CLI_IDE_SERVER_PORT / GEMINI_CLI_IDE_PID environment variables.
//
// Gemini sees the selection (ide/contextUpdate) and shows its edits through
// AgentDiffReview (openDiff, ide/diffAccepted, ide/diffRejected). Gemini
// writes accepted files itself.

@class AgentEditorContext;

@interface GeminiIDEServer : NSObject
- (instancetype)initWithContext:(AgentEditorContext*)context;
- (void)start;
- (void)stop; // removes the discovery file, drops clients and dismisses pending diffs

// The local port once the discovery file is written, 0 before.
@property (nonatomic, readonly) uint16_t port;

// Called when the agent proposes an edit, before its diff is shown.
@property (nonatomic, copy) void(^diffHandler)(void);

// Environment for a gemini process that should connect to this window.
@property (nonatomic, readonly) NSDictionary<NSString*, NSString*>* environment;

// Removes discovery files left behind by TextMate processes that are gone.
+ (void)removeStaleDiscoveryFiles;
@end
