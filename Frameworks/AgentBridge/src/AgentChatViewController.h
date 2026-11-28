// Chat with an agent reached through an AgentSession (the Anthropic API or an
// ACP agent), shown in the agent pane.

#import "AgentSession.h"

@class AgentEditorContext;

@interface AgentChatViewController : NSViewController
- (instancetype)initWithSession:(id <AgentSession>)session context:(AgentEditorContext*)context;
@property (nonatomic, readonly, getter = isBusy) BOOL busy; // a turn is running or the agent is starting
- (void)focusInput;
- (void)shutdown; // stops the agent
@end
