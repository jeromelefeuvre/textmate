// What the agent chat window drives, independent of how the agent is reached:
// an ACP agent started as a subprocess (AcpClient) or Claude called directly
// through the Anthropic API (AnthropicAgent).

@protocol AgentSession;

typedef NS_ENUM(NSInteger, AgentSessionState) {
	AgentSessionStateIdle,       // not started
	AgentSessionStateStarting,   // connecting to the agent
	AgentSessionStateReady,
	AgentSessionStatePrompting,  // a turn is running
};

@protocol AgentSessionDelegate <NSObject>
- (void)agentSession:(id <AgentSession>)session didChangeState:(AgentSessionState)state;
- (void)agentSession:(id <AgentSession>)session didReceiveText:(NSString*)text isThought:(BOOL)isThought;
- (void)agentSession:(id <AgentSession>)session didReceiveUserText:(NSString*)text isFirstChunk:(BOOL)isFirstChunk;
- (void)agentSession:(id <AgentSession>)session didStartToolCall:(NSString*)title kind:(NSString*)kind;
- (void)agentSession:(id <AgentSession>)session toolCall:(NSString*)title didFinishWithStatus:(NSString*)status; // completed, failed
- (void)agentSession:(id <AgentSession>)session didUpdatePlan:(NSArray<NSDictionary*>*)entries;
- (void)agentSession:(id <AgentSession>)session didFinishTurnWithStopReason:(NSString*)stopReason;
- (void)agentSession:(id <AgentSession>)session didFailWithMessage:(NSString*)message;
// options are ACP PermissionOption dictionaries (optionId, name, kind); call
// completion with the chosen optionId, or nil to cancel.
- (void)agentSession:(id <AgentSession>)session requestPermissionFor:(NSString*)title options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion;
- (void)agentSession:(id <AgentSession>)session requestPermissionForToolCall:(NSDictionary*)toolCall title:(NSString*)title options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion;
- (void)agentSessionDidCancelPendingPermission:(id <AgentSession>)session;
- (void)agentSession:(id <AgentSession>)session didUpdateConfiguration:(NSArray<NSDictionary*>*)configOptions modes:(NSDictionary*)modes models:(NSDictionary*)models;
- (void)agentSession:(id <AgentSession>)session didUpdateAvailableSessions:(NSArray<NSDictionary*>*)sessions;
@optional
- (void)agentSession:(id <AgentSession>)session didUpdateTitle:(NSString*)title; // ACP session_info_update
@end

@protocol AgentSession <NSObject>
@property (nonatomic, weak) id <AgentSessionDelegate> delegate;
@property (nonatomic, readonly) AgentSessionState state;
@property (nonatomic, readonly) NSString* agentName;

// Starts the agent on first use.
- (void)sendPrompt:(NSString*)text includeSelection:(BOOL)includeSelection;
- (void)cancelTurn;
- (void)stop;
@end
