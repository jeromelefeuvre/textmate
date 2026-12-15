// The agent pane along the right edge of a project window: its tabs at the
// top (+ opens a tab on an agent; a tab's context menu restarts or closes
// it), the agent of the selected tab below.
//
// Command-line agents (Claude Code, Gemini CLI) run in an embedded terminal
// with their own interface and their own sign-in; TextMate only hosts them.
// Claude through the Anthropic API and ACP agents (Antigravity, Claude and
// Codex through their adapters) use the chat view, driven by an AgentSession.
//
// The pane has tabs, each running its own agent session (two tabs on one
// agent are two sessions). Background tabs keep running; sessions end when
// their tab or the window closes. Closing the last tab hides the pane.

@class AgentEditorContext;
@class AgentSelection;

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
// For each restored tab, in the same order: its names and its session
// ("title", "automaticTitle", "session"), as tabStates gave them. A tab
// whose session can still be found resumes it.
@property (nonatomic, copy) NSArray<NSDictionary*>* restoredTabStates;

@property (nonatomic, readonly) NSArray<NSString*>* tabAgentIdentifiers;
@property (nonatomic, readonly) NSArray<NSDictionary*>* tabStates;
@property (nonatomic, readonly) NSInteger selectedTabIndex;
// Called when tabs are opened, closed, selected or change agent.
@property (nonatomic, copy) void(^stateChangeHandler)(void);

- (void)focusAgent;
// Hands the editor's selection (or its file) to the agent of the current
// tab: a terminal agent gets "@path#L5-10" typed into its prompt, a chat gets
// it in the message being written with "Include selection" on. Nothing is
// sent: the user finishes the prompt.
- (void)sendSelection:(AgentSelection*)selection;
// The agent asked for the user through another channel than its tab (a
// diff from the IDE server): its running tabs in the background get a dot.
// A window's IDE server is shared by its tabs on that agent, so all of them
// are marked.
- (void)agent:(NSString*)agentIdentifier needsAttention:(NSString*)message;
- (void)shutdown; // stops the agent of every tab
@end
