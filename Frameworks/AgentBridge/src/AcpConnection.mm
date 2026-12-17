#import <Preferences/AgentShell.h>
#import "AcpConnection.h"
#import <os/log.h>

static os_log_t Log ()
{
	static os_log_t log = os_log_create("com.macromates.TextMate", "AcpConnection");
	return log;
}

static NSUInteger const kStderrTailLength = 4096;

@interface AcpConnection ()
{
	NSString* _command;
	NSString* _directory;
	NSTask* _task;
	NSFileHandle* _stdin;
	dispatch_queue_t _writeQueue;
	NSMutableData* _stdoutBuffer;
	NSMutableString* _stderrTail;
	NSInteger _nextRequestId;
	NSMutableDictionary<NSNumber*, AcpResponseHandler>* _pending;
}
@end

@implementation AcpConnection
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory
{
	if(self = [super init])
	{
		_command      = command;
		_directory    = directory;
		_writeQueue   = dispatch_queue_create("com.macromates.TextMate.AcpConnection.write", DISPATCH_QUEUE_SERIAL);
		_stdoutBuffer = [NSMutableData data];
		_stderrTail   = [NSMutableString string];
		_pending      = [NSMutableDictionary dictionary];
	}
	return self;
}

- (void)dealloc
{
	[self terminate];
}

- (BOOL)isRunning
{
	return _task.isRunning;
}

- (BOOL)launch:(NSError**)error
{
	if(_task)
		return YES;

	NSPipe* inPipe  = [NSPipe pipe];
	NSPipe* outPipe = [NSPipe pipe];
	NSPipe* errPipe = [NSPipe pipe];

	NSTask* task = [NSTask new];
	// The user's login shell, with the PATH of an interactive one: not -i
	// itself, whose rc files may print into the protocol's stdout.
	task.executableURL       = [NSURL fileURLWithPath:AgentShellPath()];
	task.arguments           = @[ @"-l", @"-c", [@"exec " stringByAppendingString:_command] ];
	task.environment         = AgentShellEnvironment();
	task.currentDirectoryURL = [NSURL fileURLWithPath:_directory ?: NSHomeDirectory() isDirectory:YES];
	task.standardInput       = inPipe;
	task.standardOutput      = outPipe;
	task.standardError       = errPipe;

	__weak AcpConnection* weakSelf = self;
	outPipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle* handle){
		NSData* data = handle.availableData;
		dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf didReadStdout:data]; });
	};
	errPipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle* handle){
		NSData* data = handle.availableData;
		dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf didReadStderr:data]; });
	};
	task.terminationHandler = ^(NSTask* task){
		outPipe.fileHandleForReading.readabilityHandler = nil;
		errPipe.fileHandleForReading.readabilityHandler = nil;
		int status = task.terminationStatus;
		dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf didTerminateWithStatus:status]; });
	};

	if(![task launchAndReturnError:error])
		return NO;

	_task  = task;
	_stdin = inPipe.fileHandleForWriting;
	os_log_info(Log(), "Started agent: %{public}@", _command);
	return YES;
}

- (void)terminate
{
	if(_task.isRunning)
		[_task terminate];
	[_stdin closeFile];
	_stdin = nil;
}

// ===========
// = Reading =
// ===========

- (void)didReadStdout:(NSData*)data
{
	if(data.length == 0)
		return;
	[_stdoutBuffer appendData:data];

	while(true)
	{
		NSRange newline = [_stdoutBuffer rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, _stdoutBuffer.length)];
		if(newline.location == NSNotFound)
			break;

		NSData* line = [_stdoutBuffer subdataWithRange:NSMakeRange(0, newline.location)];
		[_stdoutBuffer replaceBytesInRange:NSMakeRange(0, NSMaxRange(newline)) withBytes:NULL length:0];
		if(line.length == 0)
			continue;

		id message = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
		if([message isKindOfClass:[NSDictionary class]])
			[self handleMessage:message];
		else
			os_log_error(Log(), "Ignoring non-JSON line from agent: %{public}@", [[NSString alloc] initWithData:line encoding:NSUTF8StringEncoding]);
	}
}

- (void)didReadStderr:(NSData*)data
{
	if(NSString* str = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding])
	{
		[_stderrTail appendString:str];
		if(_stderrTail.length > kStderrTailLength)
			[_stderrTail deleteCharactersInRange:NSMakeRange(0, _stderrTail.length - kStderrTailLength)];
	}
}

- (void)didTerminateWithStatus:(int)status
{
	os_log_info(Log(), "Agent exited with status %d", status);
	_task  = nil;
	_stdin = nil;

	NSDictionary* error = @{ @"code": @(-32603), @"message": @"The agent process exited" };
	NSDictionary<NSNumber*, AcpResponseHandler>* pending = [_pending copy];
	[_pending removeAllObjects];
	for(NSNumber* requestId in pending)
		((AcpResponseHandler)pending[requestId])(nil, error);

	if(self.terminationHandler)
		self.terminationHandler(status, [_stderrTail copy]);
}

- (void)handleMessage:(NSDictionary*)message
{
	id requestId     = message[@"id"];
	NSString* method = message[@"method"];

	if(method && requestId) // request from the agent
	{
		__weak AcpConnection* weakSelf = self;
		AcpResponseHandler respond = ^(id result, NSDictionary* error){
			if(error)
				[weakSelf write:@{ @"jsonrpc": @"2.0", @"id": requestId, @"error": error }];
			else
				[weakSelf write:@{ @"jsonrpc": @"2.0", @"id": requestId, @"result": result ?: [NSNull null] }];
		};
		if(self.requestHandler)
			self.requestHandler(method, message[@"params"], respond);
		else
			respond(nil, @{ @"code": @(-32601), @"message": [NSString stringWithFormat:@"Method not found: %@", method] });
	}
	else if(method) // notification
	{
		if(self.notificationHandler)
			self.notificationHandler(method, message[@"params"]);
	}
	else if([requestId isKindOfClass:[NSNumber class]]) // response
	{
		if(AcpResponseHandler handler = _pending[requestId])
		{
			[_pending removeObjectForKey:requestId];
			handler(message[@"result"], message[@"error"]);
		}
	}
}

// ===========
// = Writing =
// ===========

- (void)write:(NSDictionary*)message
{
	NSFileHandle* handle = _stdin;
	if(!handle)
		return;

	// NSJSONSerialization never emits raw newlines without the pretty-print
	// option, so one message is one line as the transport requires.
	NSMutableData* data = [[NSJSONSerialization dataWithJSONObject:message options:NSJSONWritingWithoutEscapingSlashes error:nil] mutableCopy];
	if(!data)
		return (void)os_log_error(Log(), "Could not serialize message for the agent");
	[data appendBytes:"\n" length:1];

	dispatch_async(_writeQueue, ^{
		NSError* error;
		if(![handle writeData:data error:&error])
			os_log_error(Log(), "Write to agent failed: %{public}@", error);
	});
}

- (void)sendRequest:(NSString*)method params:(NSDictionary*)params completion:(AcpResponseHandler)completion
{
	if(!_stdin)
		return completion(nil, @{ @"code": @(-32603), @"message": @"The agent is not running" });

	NSNumber* requestId = @(_nextRequestId++);
	_pending[requestId] = [completion copy];
	[self write:@{ @"jsonrpc": @"2.0", @"id": requestId, @"method": method, @"params": params ?: @{ } }];
}

- (void)sendNotification:(NSString*)method params:(NSDictionary*)params
{
	[self write:@{ @"jsonrpc": @"2.0", @"method": method, @"params": params ?: @{ } }];
}
@end
