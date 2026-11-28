// The command-line agents TextMate can host in its agent pane, whether they
// are installed (as seen by the user's login shell), and how to install them.

extern NSString* const AgentInstallationsDidChangeNotification;

@interface AgentInstallation : NSObject
@property (nonatomic, readonly) NSString* identifier;     // claude, gemini, codex
@property (nonatomic, readonly) NSString* title;
@property (nonatomic, readonly) NSString* command;        // what the pane runs
@property (nonatomic, readonly) NSString* installCommand; // shell command shown and run by Install
@property (nonatomic, readonly) BOOL requiresNode;        // installed through npm

// Valid once AgentInstallations has checked (see hasChecked).
@property (nonatomic, readonly, getter = isInstalled) BOOL installed;
@property (nonatomic, readonly) NSString* path;
@property (nonatomic, readonly) NSString* version;
@end

@interface AgentInstallations : NSObject
@property (class, nonatomic, readonly) NSArray<AgentInstallation*>* agents;
@property (class, nonatomic, readonly) BOOL hasChecked;
@property (class, nonatomic, readonly) BOOL nodeInstalled; // npm found

// Looks the agents up in a login shell, once; refresh looks again. The
// completion and the notification arrive on the main queue.
+ (void)checkWithCompletion:(void(^)(void))completion;
+ (void)refresh;

// Runs the agent's install command in a login shell, then checks again.
+ (void)install:(AgentInstallation*)agent completion:(void(^)(BOOL success, NSString* output))completion;
@end
