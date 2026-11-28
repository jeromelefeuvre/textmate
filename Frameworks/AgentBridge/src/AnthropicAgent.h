// Claude through the Anthropic Messages API, with the agent loop running in
// TextMate. Tools are limited to the project folder: reading, listing and
// searching files, and editing them through AgentDiffReview, so every change
// is accepted or rejected by the user. There is no shell tool.
//
// The API key comes from the keychain (Settings > Agents), or from
// ANTHROPIC_API_KEY when TextMate was started from a shell that sets it.
// ANTHROPIC_BASE_URL redirects requests to a gateway, as in the SDKs.

#import "AgentSession.h"

@class AgentEditorContext;

@interface AnthropicAgent : NSObject <AgentSession>
- (instancetype)initWithContext:(AgentEditorContext*)context;
@property (nonatomic, weak) id <AgentSessionDelegate> delegate;
@property (nonatomic, readonly) AgentSessionState state;
@property (nonatomic, readonly) NSString* agentName;
@end
