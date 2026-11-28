// The agent pane along the right edge of a project window: a picker for the
// agent at the top, the agent below.
//
// Command-line agents (Claude Code, Gemini CLI, Codex) run in an embedded
// terminal with their own interface and their own sign-in; TextMate only
// hosts them. Claude through the Anthropic API and ACP agents use the chat
// view, driven by an AgentSession.
//
// Each agent keeps its own session: picking another agent hides the current
// one without stopping it. Sessions end with the window, or from the picker.

@class AgentEditorContext;

@interface AgentPaneController : NSViewController
- (instancetype)initWithContext:(AgentEditorContext*)context;

// Extra environment for an agent's process, asked for each time one starts
// (Claude Code gets the port of the window's IDE server).
@property (nonatomic, copy) NSDictionary<NSString*, NSString*>*(^environmentProvider)(NSString* agentIdentifier);
@property (nonatomic, copy) void(^closeHandler)(void);

// The agent to show first, when available (the window's remembered choice).
@property (nonatomic, copy) NSString* preferredAgentIdentifier;
@property (nonatomic, readonly) NSString* agentIdentifier;
// Called when the user picks another agent.
@property (nonatomic, copy) void(^agentChangeHandler)(NSString* agentIdentifier);

- (void)focusAgent;
- (void)shutdown; // stops every agent session of the pane
@end
