// A command running under a pseudo-terminal, as a terminal emulator runs it.
// The command goes through the user's login shell so it finds what is on
// their PATH. Callbacks arrive on the main queue.

@interface AgentPty : NSObject
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory environment:(NSDictionary<NSString*, NSString*>*)environment;

@property (nonatomic, copy) void(^outputHandler)(NSData* data);
@property (nonatomic, copy) void(^exitHandler)(int status);
@property (nonatomic, readonly, getter = isRunning) BOOL running;

- (BOOL)launchWithColumns:(unsigned short)columns rows:(unsigned short)rows error:(NSError**)error;
- (void)writeData:(NSData*)data;
- (void)resizeToColumns:(unsigned short)columns rows:(unsigned short)rows;
- (void)terminate; // SIGHUP to the process group, as closing a terminal window does
@end
