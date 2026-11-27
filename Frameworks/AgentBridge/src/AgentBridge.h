// Entry point of the agent integration: creates an editor context for every
// project window and attaches the enabled agent transports to it.

@interface AgentBridge : NSObject
+ (void)start;
@end
