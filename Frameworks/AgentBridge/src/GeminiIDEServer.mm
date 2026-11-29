#import "GeminiIDEServer.h"
#import "GeminiHTTP.h"
#import "AgentEditorContext.h"
#import "AgentDiffReview.h"
#import <Network/Network.h>
#import <os/log.h>
#import <sys/stat.h>

static NSUInteger const kMaxSelectedTextBytes = 16 * 1024;     // Gemini truncates there too
static NSTimeInterval const kKeepAliveInterval = 30;           // undici drops idle bodies after 300 s
static NSString* const kDefaultProtocolVersion = @"2025-06-18";

static os_log_t Log ()
{
	static os_log_t log = os_log_create("com.macromates.TextMate", "GeminiIDEServer");
	return log;
}

// Node's os.tmpdir(): $TMPDIR without its trailing slash.
static NSString* DiscoveryDirectory ()
{
	NSString* tmp = NSProcessInfo.processInfo.environment[@"TMPDIR"] ?: NSTemporaryDirectory();
	while(tmp.length > 1 && [tmp hasSuffix:@"/"])
		tmp = [tmp substringToIndex:tmp.length - 1];
	return [tmp stringByAppendingPathComponent:[NSString stringWithFormat:@"gemini-ide-%u", getuid()]];
}

// The directory must be ours, private, and not a symbolic link: Gemini CLI
// ignores it otherwise.
static BOOL PrepareDiscoveryDirectory (NSString* path)
{
	char const* fsPath = path.fileSystemRepresentation;
	if(mkdir(fsPath, 0700) != 0 && errno != EEXIST)
		return NO;
	struct stat sb;
	if(lstat(fsPath, &sb) != 0 || !S_ISDIR(sb.st_mode) || sb.st_uid != getuid())
		return NO;
	if((sb.st_mode & 077) != 0 && chmod(fsPath, 0700) != 0)
		return NO;
	return YES;
}

static NSData* JSONData (id object)
{
	return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil] ?: [NSData data];
}

// ===========
// = Clients =
// ===========

@interface GeminiIDEClient : NSObject
@property (nonatomic) nw_connection_t connection;
@property (nonatomic) NSMutableData* buffer;
@property (nonatomic) BOOL isEventStream; // a GET /mcp stream kept open for notifications
@end

@implementation GeminiIDEClient
@end

// ==========
// = Server =
// ==========

@interface GeminiIDEServer () <AgentEditorContextObserver>
{
	AgentEditorContext* _context;
	NSString* _authToken;
	NSString* _sessionId;
	nw_listener_t _listener;
	NSString* _discoveryFilePath;
	NSMutableArray<GeminiIDEClient*>* _clients;
	NSMutableDictionary<NSString*, AgentDiffReview*>* _reviews;   // keyed by file path
	NSMutableDictionary<NSString*, NSString*>* _proposedContents; // keyed by file path
	NSTimer* _keepAliveTimer;
}
- (void)presentDiffAtPath:(NSString*)path proposed:(NSString*)proposed;
@end

@implementation GeminiIDEServer
- (instancetype)initWithContext:(AgentEditorContext*)context
{
	if(self = [super init])
	{
		_context          = context;
		_authToken        = [NSString stringWithFormat:@"%@%@", NSUUID.UUID.UUIDString, NSUUID.UUID.UUIDString];
		_authToken        = [[_authToken stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
		_sessionId        = NSUUID.UUID.UUIDString.lowercaseString;
		_clients          = [NSMutableArray array];
		_reviews          = [NSMutableDictionary dictionary];
		_proposedContents = [NSMutableDictionary dictionary];
	}
	return self;
}

- (void)dealloc
{
	[self stop];
}

- (uint16_t)port
{
	return _discoveryFilePath && _listener ? nw_listener_get_port(_listener) : 0;
}

- (NSDictionary<NSString*, NSString*>*)environment
{
	uint16_t port = self.port;
	if(!port)
		return @{ };
	return @{
		@"GEMINI_CLI_IDE_SERVER_PORT":    [NSString stringWithFormat:@"%u", port],
		@"GEMINI_CLI_IDE_PID":            [NSString stringWithFormat:@"%d", getpid()],
		@"GEMINI_CLI_IDE_WORKSPACE_PATH": [_context.workspaceFolders componentsJoinedByString:@":"],
		@"GEMINI_CLI_IDE_AUTH_TOKEN":     _authToken,
	};
}

// =============
// = Lifecycle =
// =============

- (void)start
{
	if(_listener)
		return;

	nw_parameters_t parameters = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
	nw_parameters_set_local_endpoint(parameters, nw_endpoint_create_host("127.0.0.1", "0"));
	_listener = nw_listener_create(parameters);
	nw_listener_set_queue(_listener, dispatch_get_main_queue());

	__weak GeminiIDEServer* weakSelf = self;
	nw_listener_set_state_changed_handler(_listener, ^(nw_listener_state_t state, nw_error_t error){
		if(state == nw_listener_state_ready)
			[weakSelf writeDiscoveryFile];
		else if(state == nw_listener_state_failed)
			os_log_error(Log(), "Listener failed: %{public}@", error);
	});
	nw_listener_set_new_connection_handler(_listener, ^(nw_connection_t connection){
		[weakSelf acceptConnection:connection];
	});
	nw_listener_start(_listener);

	[_context addObserver:self];
	_keepAliveTimer = [NSTimer scheduledTimerWithTimeInterval:kKeepAliveInterval repeats:YES block:^(NSTimer* timer){
		[weakSelf sendToEventStreams:[@": keep-alive\n\n" dataUsingEncoding:NSUTF8StringEncoding]];
	}];
}

- (void)stop
{
	[_context removeObserver:self];
	[_keepAliveTimer invalidate];
	_keepAliveTimer = nil;

	NSArray* reviews = _reviews.allValues;
	[_reviews removeAllObjects];
	[_proposedContents removeAllObjects];
	for(AgentDiffReview* review in reviews)
		[review dismiss];

	for(GeminiIDEClient* client in [_clients copy])
		nw_connection_cancel(client.connection);
	[_clients removeAllObjects];

	if(_listener)
	{
		nw_listener_cancel(_listener);
		_listener = nil;
	}
	[self removeDiscoveryFile];
}

// ==================
// = Discovery file =
// ==================

- (void)writeDiscoveryFile
{
	NSString* directory = DiscoveryDirectory();
	if(!PrepareDiscoveryDirectory(directory))
		return (void)os_log_error(Log(), "Cannot use %{public}@ for Gemini CLI discovery", directory);

	NSString* path = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"gemini-ide-server-%d-%u.json", getpid(), nw_listener_get_port(_listener)]];
	NSData* data = JSONData(@{
		@"port":          @(nw_listener_get_port(_listener)),
		@"workspacePath": [_context.workspaceFolders componentsJoinedByString:@":"],
		@"authToken":     _authToken,
		@"ideInfo":       @{ @"name": @"textmate", @"displayName": @"TextMate" },
	});

	// Write a private temporary file, then rename it into place.
	NSString* temporary = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.tmp", NSUUID.UUID.UUIDString]];
	int fd = open(temporary.fileSystemRepresentation, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC, 0600);
	if(fd == -1)
		return (void)os_log_error(Log(), "Cannot create %{public}@: %{errno}d", temporary, errno);
	BOOL written = write(fd, data.bytes, data.length) == (ssize_t)data.length;
	close(fd);
	if(!written || rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) != 0)
	{
		unlink(temporary.fileSystemRepresentation);
		return (void)os_log_error(Log(), "Cannot write %{public}@", path);
	}
	_discoveryFilePath = path;
	os_log_info(Log(), "Listening, discovery file %{public}@", path);
}

- (void)removeDiscoveryFile
{
	if(_discoveryFilePath)
		unlink(_discoveryFilePath.fileSystemRepresentation);
	_discoveryFilePath = nil;
}

+ (void)removeStaleDiscoveryFiles
{
	NSString* directory = DiscoveryDirectory();
	NSRegularExpression* pattern = [NSRegularExpression regularExpressionWithPattern:@"^gemini-ide-server-(\\d+)-\\d+\\.json$" options:0 error:nil];
	for(NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil])
	{
		NSTextCheckingResult* match = [pattern firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
		if(!match)
			continue;
		pid_t pid = [[name substringWithRange:[match rangeAtIndex:1]] intValue];
		if(pid <= 0 || pid == getpid() || kill(pid, 0) == 0 || errno != ESRCH)
			continue;

		// Only our own files: other editors clean up after themselves.
		NSString* path = [directory stringByAppendingPathComponent:name];
		NSDictionary* info = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] ?: [NSData data] options:0 error:nil];
		if([info isKindOfClass:[NSDictionary class]] && [info[@"ideInfo"][@"name"] isEqual:@"textmate"])
			[NSFileManager.defaultManager removeItemAtPath:path error:nil];
	}
}

// ===============
// = Connections =
// ===============

- (void)acceptConnection:(nw_connection_t)connection
{
	GeminiIDEClient* client = [GeminiIDEClient new];
	client.connection = connection;
	client.buffer     = [NSMutableData data];
	[_clients addObject:client];

	__weak GeminiIDEServer* weakSelf = self;
	__weak GeminiIDEClient* weakClient = client;
	nw_connection_set_queue(connection, dispatch_get_main_queue());
	nw_connection_set_state_changed_handler(connection, ^(nw_connection_state_t state, nw_error_t error){
		if(state == nw_connection_state_failed || state == nw_connection_state_cancelled)
		{
			GeminiIDEServer* strongSelf = weakSelf;
			if(GeminiIDEClient* strongClient = weakClient)
				[strongSelf->_clients removeObject:strongClient];
		}
	});
	nw_connection_start(connection);
	[self receiveOn:client];
}

- (void)receiveOn:(GeminiIDEClient*)client
{
	__weak GeminiIDEServer* weakSelf = self;
	__weak GeminiIDEClient* weakClient = client;
	nw_connection_receive(client.connection, 1, UINT32_MAX, ^(dispatch_data_t content, nw_content_context_t context, bool isComplete, nw_error_t error){
		GeminiIDEServer* strongSelf = weakSelf;
		GeminiIDEClient* strongClient = weakClient;
		if(!strongSelf || !strongClient)
			return;

		if(content)
			[strongClient.buffer appendData:(NSData*)content];

		while(!strongClient.isEventStream)
		{
			GeminiHTTPRequest* request;
			GeminiHTTPParseResult result = GeminiHTTPParseRequest(strongClient.buffer, &request);
			if(result == GeminiHTTPParseIncomplete)
				break;
			if(result == GeminiHTTPParseInvalid)
				return [strongSelf send:GeminiHTTPResponse(400, @{ @"Connection": @"close" }, nil) to:strongClient close:YES];
			[strongSelf handleRequest:request from:strongClient];
		}

		if(error || isComplete)
			nw_connection_cancel(strongClient.connection);
		else
			[strongSelf receiveOn:strongClient];
	});
}

- (void)send:(NSData*)data to:(GeminiIDEClient*)client close:(BOOL)close
{
	dispatch_data_t content = dispatch_data_create(data.bytes, data.length, dispatch_get_main_queue(), DISPATCH_DATA_DESTRUCTOR_DEFAULT);
	nw_connection_t connection = client.connection;
	nw_connection_send(connection, content, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t error){
		if(close || error)
			nw_connection_cancel(connection);
	});
}

// ============
// = Requests =
// ============

- (void)handleRequest:(GeminiHTTPRequest*)request from:(GeminiIDEClient*)client
{
	if(![request.path isEqualToString:@"/mcp"])
		return [self send:GeminiHTTPResponse(404, @{ }, nil) to:client close:NO];

	NSString* authorization = request.headers[@"authorization"];
	if(![authorization isEqualToString:[@"Bearer " stringByAppendingString:_authToken]])
	{
		os_log_error(Log(), "Rejected a request without a valid token");
		return [self send:GeminiHTTPResponse(401, @{ @"Connection": @"close" }, nil) to:client close:YES];
	}

	if([request.method isEqualToString:@"GET"])
	{
		// The stream for server notifications, as chunks that never end.
		client.isEventStream = YES;
		NSString* head = [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nTransfer-Encoding: chunked\r\nMcp-Session-Id: %@\r\n\r\n", _sessionId];
		[self send:[head dataUsingEncoding:NSUTF8StringEncoding] to:client close:NO];
		[self sendContextUpdate];
		return;
	}
	if([request.method isEqualToString:@"DELETE"])
		return [self send:GeminiHTTPResponse(200, @{ }, nil) to:client close:NO];
	if(![request.method isEqualToString:@"POST"])
		return [self send:GeminiHTTPResponse(405, @{ @"Allow": @"GET, POST, DELETE" }, nil) to:client close:NO];

	id message = [NSJSONSerialization JSONObjectWithData:request.body options:0 error:nil];
	if([message isKindOfClass:[NSArray class]])
	{
		NSMutableArray* responses = [NSMutableArray array];
		for(id item in message)
		{
			if(NSDictionary* response = [self responseToMessage:item])
				[responses addObject:response];
		}
		if(!responses.count)
			return [self send:GeminiHTTPResponse(202, @{ }, nil) to:client close:NO];
		return [self send:GeminiHTTPResponse(200, @{ @"Content-Type": @"application/json", @"Mcp-Session-Id": _sessionId }, JSONData(responses)) to:client close:NO];
	}
	if(![message isKindOfClass:[NSDictionary class]])
		return [self send:GeminiHTTPResponse(400, @{ @"Content-Type": @"application/json" }, JSONData(@{ @"jsonrpc": @"2.0", @"id": [NSNull null], @"error": @{ @"code": @(-32700), @"message": @"Parse error" } })) to:client close:NO];

	NSDictionary* response = [self responseToMessage:message];
	if(!response) // a notification or a response
		return [self send:GeminiHTTPResponse(202, @{ }, nil) to:client close:NO];
	[self send:GeminiHTTPResponse(200, @{ @"Content-Type": @"application/json", @"Mcp-Session-Id": _sessionId }, JSONData(response)) to:client close:NO];
}

// Nil for notifications.
- (NSDictionary*)responseToMessage:(NSDictionary*)message
{
	if(![message isKindOfClass:[NSDictionary class]])
		return nil;
	id requestId = message[@"id"];
	NSString* method = message[@"method"];
	if(!requestId || ![method isKindOfClass:[NSString class]])
		return nil;

	NSDictionary* params = [message[@"params"] isKindOfClass:[NSDictionary class]] ? message[@"params"] : @{ };
	id result = nil;
	NSDictionary* error = nil;

	if([method isEqualToString:@"initialize"])
	{
		NSString* requested = params[@"protocolVersion"];
		result = @{
			@"protocolVersion": [requested isKindOfClass:[NSString class]] ? requested : kDefaultProtocolVersion,
			@"capabilities":    @{ @"tools": @{ @"listChanged": @NO } },
			@"serverInfo":      @{ @"name": @"textmate-gemini-companion", @"version": @"1.0" },
		};
	}
	else if([method isEqualToString:@"ping"])
	{
		result = @{ };
	}
	else if([method isEqualToString:@"tools/list"])
	{
		NSDictionary* string = @{ @"type": @"string" };
		result = @{ @"tools": @[
			@{ @"name": @"openDiff",  @"description": @"Show a proposed change to a file in TextMate; the outcome arrives as ide/diffAccepted or ide/diffRejected", @"inputSchema": @{ @"type": @"object", @"properties": @{ @"filePath": string, @"newContent": string }, @"required": @[ @"filePath", @"newContent" ] } },
			@{ @"name": @"closeDiff", @"description": @"Close a diff opened by openDiff and return its content", @"inputSchema": @{ @"type": @"object", @"properties": @{ @"filePath": string }, @"required": @[ @"filePath" ] } },
		] };
	}
	else if([method isEqualToString:@"tools/call"])
	{
		NSString* name = params[@"name"];
		NSDictionary* arguments = [params[@"arguments"] isKindOfClass:[NSDictionary class]] ? params[@"arguments"] : @{ };
		if([name isEqual:@"openDiff"])
			result = [self openDiff:arguments];
		else if([name isEqual:@"closeDiff"])
			result = [self closeDiff:arguments];
		else
			error = @{ @"code": @(-32602), @"message": [NSString stringWithFormat:@"Unknown tool: %@", name] };
	}
	else
	{
		error = @{ @"code": @(-32601), @"message": [NSString stringWithFormat:@"Method not found: %@", method] };
	}

	return error ? @{ @"jsonrpc": @"2.0", @"id": requestId, @"error": error } : @{ @"jsonrpc": @"2.0", @"id": requestId, @"result": result };
}

static NSDictionary* ToolText (NSString* text, BOOL isError)
{
	return @{ @"content": @[ @{ @"type": @"text", @"text": text ?: @"" } ], @"isError": @(isError) };
}

- (NSDictionary*)openDiff:(NSDictionary*)arguments
{
	NSString* path     = arguments[@"filePath"];
	NSString* proposed = arguments[@"newContent"];
	if(![path isKindOfClass:[NSString class]] || !path.isAbsolutePath || ![proposed isKindOfClass:[NSString class]])
		return ToolText(@"openDiff needs an absolute filePath and newContent", YES);

	[self closeReviewAtPath:path];
	if(![_context workspacePathForPath:path])	// External project or a symlink that leaves the workspace.
	{
		NSAlert* alert = [NSAlert new];
		alert.alertStyle = NSAlertStyleWarning;
		alert.messageText = @"Gemini wants to edit a file outside this project";
		alert.informativeText = [NSString stringWithFormat:@"%@\n\nReview this change only if you intended to edit a file in another project.", path.stringByAbbreviatingWithTildeInPath];
		[alert addButtonWithTitle:@"Review Change"];
		[alert addButtonWithTitle:@"Cancel"];
		NSWindow* window = _context.window;
		if(!window)
		{
			[self sendNotification:@"ide/diffRejected" params:@{ @"filePath": path }];
			return @{ @"content": @[ ] };
		}
		__weak GeminiIDEServer* weakSelf = self;
		[alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response){
			GeminiIDEServer* strongSelf = weakSelf;
			if(!strongSelf) return;
			if(response == NSAlertFirstButtonReturn)
				[strongSelf presentDiffAtPath:path proposed:proposed];
			else
				[strongSelf sendNotification:@"ide/diffRejected" params:@{ @"filePath": path }];
		}];
		return @{ @"content": @[ ] };
	}
	[self presentDiffAtPath:path proposed:proposed];
	return @{ @"content": @[ ] };
}

- (void)presentDiffAtPath:(NSString*)path proposed:(NSString*)proposed
{
	// Gemini computed its edit against the file on disk, so that is the original.
	NSString* original = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
	AgentDiffReview* review = [[AgentDiffReview alloc] initWithPath:path originalContents:original proposedContents:proposed title:@"Gemini" context:_context];
	_reviews[path]          = review;
	_proposedContents[path] = proposed;

	__weak GeminiIDEServer* weakSelf = self;
	__weak AgentDiffReview* weakReview = review;
	review.completion = ^(AgentDiffReviewOutcome outcome){
		GeminiIDEServer* strongSelf = weakSelf;
		if(!strongSelf || strongSelf->_reviews[path] != weakReview)
			return; // closed through closeDiff, which reports nothing
		[strongSelf->_reviews removeObjectForKey:path];
		[strongSelf->_proposedContents removeObjectForKey:path];
		if(outcome == AgentDiffReviewAccepted)
			[strongSelf sendNotification:@"ide/diffAccepted" params:@{ @"filePath": path, @"content": proposed }];
		else
			[strongSelf sendNotification:@"ide/diffRejected" params:@{ @"filePath": path }];
	};
	dispatch_async(dispatch_get_main_queue(), ^{
		[review show]; // after the tool result is on its way
	});
}

- (NSDictionary*)closeDiff:(NSDictionary*)arguments
{
	NSString* path = arguments[@"filePath"];
	if(![path isKindOfClass:[NSString class]])
		return ToolText(@"closeDiff needs a filePath", YES);
	NSString* content = _proposedContents[path];
	if(!content)
		return ToolText([NSString stringWithFormat:@"No open diff for %@", path], YES);
	[self closeReviewAtPath:path];
	return ToolText(content, NO);
}

- (void)closeReviewAtPath:(NSString*)path
{
	AgentDiffReview* review = _reviews[path];
	[_reviews removeObjectForKey:path];
	[_proposedContents removeObjectForKey:path];
	[review dismiss];
}

// =================
// = Notifications =
// =================

- (void)sendToEventStreams:(NSData*)event
{
	NSMutableData* chunk = [[[NSString stringWithFormat:@"%lx\r\n", event.length] dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
	[chunk appendData:event];
	[chunk appendBytes:"\r\n" length:2];
	for(GeminiIDEClient* client in _clients)
	{
		if(client.isEventStream)
			[self send:chunk to:client close:NO];
	}
}

- (void)sendNotification:(NSString*)method params:(NSDictionary*)params
{
	NSData* json = JSONData(@{ @"jsonrpc": @"2.0", @"method": method, @"params": params });
	NSMutableData* event = [[@"event: message\ndata: " dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
	[event appendData:json];
	[event appendBytes:"\n\n" length:2];
	[self sendToEventStreams:event];
}

- (BOOL)hasEventStream
{
	for(GeminiIDEClient* client in _clients)
	{
		if(client.isEventStream)
			return YES;
	}
	return NO;
}

- (void)sendContextUpdate
{
	// Computing the selection reads the whole buffer: only for a listener.
	if(![self hasEventStream])
		return;

	NSMutableArray* openFiles = [NSMutableArray array];
	AgentSelection* selection = _context.currentSelection;
	if(selection.path && [NSFileManager.defaultManager fileExistsAtPath:selection.path])
	{
		NSMutableDictionary* file = [@{
			@"path":      selection.path,
			@"timestamp": @((long long)(NSDate.date.timeIntervalSince1970 * 1000)),
			@"isActive":  @YES,
			@"cursor":    @{ @"line": @(selection.endLine + 1), @"character": @(selection.endCharacter + 1) },
		} mutableCopy];
		if(!selection.isEmpty && selection.text.length)
		{
			NSString* text = selection.text;
			if([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaxSelectedTextBytes)
			{
				NSUInteger end = MIN(text.length, kMaxSelectedTextBytes);
				while(end > 0 && [[text substringToIndex:end] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > kMaxSelectedTextBytes)
					end = end * 3 / 4;
				text = [text substringWithRange:[text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, end)]];
			}
			file[@"selectedText"] = text;
		}
		[openFiles addObject:file];
	}
	[self sendNotification:@"ide/contextUpdate" params:@{ @"workspaceState": @{ @"openFiles": openFiles, @"isTrusted": @YES } }];
}

- (void)editorContextDidChangeSelection:(AgentEditorContext*)context
{
	[self sendContextUpdate];
}

- (void)editorContextDidChangeWorkspaceFolders:(AgentEditorContext*)context
{
	if(_discoveryFilePath)
		[self writeDiscoveryFile];
}
@end
