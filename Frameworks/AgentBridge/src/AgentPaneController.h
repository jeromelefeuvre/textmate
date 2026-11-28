// The agent pane along the right edge of a project window: a picker for the
// agent at the top, the agent below.
//
// Command-line agents (Claude Code, Gemini CLI, Codex) run in an embedded
// terminal with their own interface and their own sign-in; TextMate only
// hosts them. Claude through the Anthropic API and ACP agents use the chat
// view, driven by an AgentSession.
//
// The pane has tabs, each running its own agent session (two tabs on one
// agent are two sessions). Background tabs keep running; sessions end when
// their tab or the window closes. Closing the last tab hides the pane.

@class AgentEditorContext;

@interface AgentPaneController : NSViewController
- (instancetype)initWithContext:(AgentEditorContext*)context;

// Extra environment for an agent's process, asked for each time one starts
// (Claude Code gets the port of the window's IDE server).
@property (nonatomic, copy) NSDictionary<NSString*, NSString*>*(^environmentProvider)(NSString* agentIdentifier);
@property (nonatomic, copy) void(^closeHandler)(void);

// Tabs to recreate when the pane first loads (agent identifiers), and which
// one to select. A restored tab starts its agent when first shown.
@property (nonatomic, copy) NSArray<NSString*>* restoredTabAgentIdentifiers;
@property (nonatomic) NSInteger restoredSelectedTabIndex;

@property (nonatomic, readonly) NSArray<NSString*>* tabAgentIdentifiers;
@property (nonatomic, readonly) NSInteger selectedTabIndex;
// Called when tabs are opened, closed, selected or change agent.
@property (nonatomic, copy) void(^stateChangeHandler)(void);

- (void)focusAgent;
- (void)shutdown; // stops the agent of every tab
@end
