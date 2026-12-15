// Chat with an agent reached through an AgentSession (the Anthropic API or an
// ACP agent), shown in the agent pane.

#import "AgentSession.h"

@class AgentEditorContext;

@interface AgentChatViewController : NSViewController
- (instancetype)initWithSession:(id <AgentSession>)session context:(AgentEditorContext*)context;
@property (nonatomic, readonly, getter = isBusy) BOOL busy; // a turn is running or the agent is starting
// Called when a turn ends, the agent fails or asks for permission.
@property (nonatomic, copy) void(^attentionHandler)(NSString* message);
- (void)focusInput;
// Turns on "Include selection", appends text to the message being typed and
// focuses it.
- (void)insertReference:(NSString*)text;
// Earlier sessions the agent can resume (ACP session/list: "sessionId",
// "title"), the current one left out. canResumeSessions is NO for agents
// without history.
@property (nonatomic, readonly) BOOL canResumeSessions;
@property (nonatomic, readonly) NSArray<NSDictionary*>* previousSessions;
- (void)resumePreviousSession:(NSDictionary*)session; // clears the transcript
- (void)resumeSessionWhenReady:(NSDictionary*)session; // a tab restored with its session
@property (nonatomic, readonly) NSString* currentSessionId;
// A name for the tab: from the first message sent (fromAgent NO), then the
// title the agent gives its session (fromAgent YES).
@property (nonatomic, copy) void(^titleHandler)(NSString* title, BOOL fromAgent);
- (void)shutdown; // stops the agent
@end
