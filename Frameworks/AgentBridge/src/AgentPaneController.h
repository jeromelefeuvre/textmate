// The agent pane along the right edge of a project window: a picker for the
// agent at the top, the agent below.
//
// Command-line agents (Claude Code, Gemini CLI, Codex) run in an embedded
// terminal with their own interface and their own sign-in; TextMate only
// hosts them. Claude through the Anthropic API and ACP agents use the chat
// view, driven by an AgentSession.

@class AgentEditorContext;

@interface AgentPaneController : NSViewController
- (instancetype)initWithContext:(AgentEditorContext*)context;

// Extra environment for an agent's process, asked for each time one starts
// (Claude Code gets the port of the window's IDE server).
@property (nonatomic, copy) NSDictionary<NSString*, NSString*>*(^environmentProvider)(NSString* agentIdentifier);
@property (nonatomic, copy) void(^closeHandler)(void);

- (void)focusAgent;
- (void)shutdown; // stops the agent
@end
