// JSON-RPC 2.0 over the stdio of a child process, one message per line: the
// transport of the Agent Client Protocol (https://agentclientprotocol.com).

typedef void(^AcpResponseHandler)(id result, NSDictionary* error);

@interface AcpConnection : NSObject
// The command runs through a login shell in `directory`, so it finds what the
// user's PATH finds (npx, gemini, …).
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory;

@property (nonatomic, copy) void(^requestHandler)(NSString* method, NSDictionary* params, AcpResponseHandler respond);
@property (nonatomic, copy) void(^notificationHandler)(NSString* method, NSDictionary* params);
@property (nonatomic, copy) void(^terminationHandler)(int status, NSString* stderrTail);

@property (nonatomic, readonly, getter = isRunning) BOOL running;
- (BOOL)launch:(NSError**)error;
- (void)terminate;

- (void)sendRequest:(NSString*)method params:(NSDictionary*)params completion:(AcpResponseHandler)completion;
- (void)sendNotification:(NSString*)method params:(NSDictionary*)params;
@end
