// Agent Client Protocol session for one project window. TextMate is the
// client: it starts the agent, sends prompts, serves file reads from its
// buffers and routes file writes through AgentDiffReview. Chat rendering is
// left to the delegate.

#import "AgentSession.h"

@class AgentEditorContext;

@interface AcpClient : NSObject <AgentSession>
- (instancetype)initWithCommand:(NSString*)command context:(AgentEditorContext*)context;
@property (nonatomic, weak) id <AgentSessionDelegate> delegate;
@property (nonatomic, readonly) AgentSessionState state;
@property (nonatomic, readonly) NSString* agentName;
@property (nonatomic, readonly) NSString* currentSessionId;
// The account's plan when the agent reports one (Antigravity:
// _meta.antigravity.tier of session/new), with "name" and "upgradeUri".
@property (nonatomic, readonly) NSDictionary* accountTier;
- (void)start;
- (void)setConfigOption:(NSString*)configId value:(id)value;
- (void)setLegacyMode:(NSString*)modeId;
- (void)setLegacyModel:(NSString*)modelId;
- (void)resumeSession:(NSDictionary*)sessionInfo;
- (void)resumeSessionWhenReady:(NSDictionary*)sessionInfo; // once the agent has started
@end
