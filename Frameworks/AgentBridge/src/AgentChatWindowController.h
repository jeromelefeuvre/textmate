// Chat window for an agent attached to one project window.

#import "AgentSession.h"

@class AgentEditorContext;

@interface AgentChatWindowController : NSWindowController
- (instancetype)initWithSession:(id <AgentSession>)session context:(AgentEditorContext*)context;
- (void)shutdown; // stops the agent and closes the window
@end
