// Agent Client Protocol session for one project window. TextMate is the
// client: it starts the agent, sends prompts, serves file reads from its
// buffers and routes file writes through AgentDiffReview. Chat rendering is
// left to the delegate.

@class AcpClient;
@class AgentEditorContext;

typedef NS_ENUM(NSInteger, AcpClientState) {
	AcpClientStateIdle,       // agent not started
	AcpClientStateStarting,   // initialize / session/new in flight
	AcpClientStateReady,
	AcpClientStatePrompting,  // a turn is running
};

@protocol AcpClientDelegate <NSObject>
- (void)acpClient:(AcpClient*)client didChangeState:(AcpClientState)state;
- (void)acpClient:(AcpClient*)client didReceiveText:(NSString*)text isThought:(BOOL)isThought;
- (void)acpClient:(AcpClient*)client didStartToolCall:(NSString*)title kind:(NSString*)kind;
- (void)acpClient:(AcpClient*)client toolCall:(NSString*)title didFinishWithStatus:(NSString*)status;
- (void)acpClient:(AcpClient*)client didUpdatePlan:(NSArray<NSDictionary*>*)entries;
- (void)acpClient:(AcpClient*)client didFinishTurnWithStopReason:(NSString*)stopReason;
- (void)acpClient:(AcpClient*)client didFailWithMessage:(NSString*)message;
// options are ACP PermissionOption dictionaries (optionId, name, kind); call
// completion with the chosen optionId, or nil to cancel.
- (void)acpClient:(AcpClient*)client requestPermissionFor:(NSString*)title options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion;
@end

@interface AcpClient : NSObject
- (instancetype)initWithCommand:(NSString*)command context:(AgentEditorContext*)context;
@property (nonatomic, weak) id <AcpClientDelegate> delegate;
@property (nonatomic, readonly) AcpClientState state;
@property (nonatomic, readonly) NSString* agentName;

// Starts the agent on first use.
- (void)sendPrompt:(NSString*)text includeSelection:(BOOL)includeSelection;
- (void)cancelTurn;
- (void)stop;
@end
