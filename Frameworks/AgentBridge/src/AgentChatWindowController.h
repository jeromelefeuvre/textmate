// Chat window for an ACP agent attached to one project window.

@class AgentEditorContext;

@interface AgentChatWindowController : NSWindowController
- (instancetype)initWithCommand:(NSString*)command context:(AgentEditorContext*)context;
- (void)shutdown; // stops the agent and closes the window
@end
