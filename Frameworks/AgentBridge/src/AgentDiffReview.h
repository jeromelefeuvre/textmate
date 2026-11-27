// Asks the user to accept or reject an edit an agent proposes for one file.

@class AgentEditorContext;

typedef NS_ENUM(NSInteger, AgentDiffReviewOutcome) {
	AgentDiffReviewAccepted,
	AgentDiffReviewRejected,
	AgentDiffReviewDismissed, // closed by the user or by the agent
};

@interface AgentDiffReview : NSObject
- (instancetype)initWithPath:(NSString*)path originalContents:(NSString*)original proposedContents:(NSString*)proposed title:(NSString*)title context:(AgentEditorContext*)context;
@property (nonatomic, readonly) NSString* path;
@property (nonatomic, readonly) NSString* title;
@property (nonatomic, copy) void(^completion)(AgentDiffReviewOutcome outcome);
- (void)show;
- (void)dismiss; // completes with AgentDiffReviewDismissed unless already completed
@end
