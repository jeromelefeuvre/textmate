#import "AcpClient.h"
#import "AcpConnection.h"
#import "AgentEditorContext.h"
#import "AgentDiffReview.h"

static NSInteger const kProtocolVersion = 1;

@interface AcpClient ()
{
	NSString* _command;
	AgentEditorContext* _context;
	AcpConnection* _connection;
	NSString* _sessionId;
	NSMutableArray<void(^)(void)>* _whenReady;
	NSMutableDictionary<NSString*, NSString*>* _toolCallTitles;
	NSMutableArray<void(^)(void)>* _pendingCancellations; // answer outstanding permission requests on cancel
	NSMutableSet<AgentDiffReview*>* _reviews;
}
@property (nonatomic, readwrite) AcpClientState state;
@property (nonatomic, readwrite) NSString* agentName;
@end

@implementation AcpClient
- (instancetype)initWithCommand:(NSString*)command context:(AgentEditorContext*)context
{
	if(self = [super init])
	{
		_command              = command;
		_context              = context;
		_agentName            = @"Agent";
		_whenReady            = [NSMutableArray array];
		_toolCallTitles       = [NSMutableDictionary dictionary];
		_pendingCancellations = [NSMutableArray array];
		_reviews              = [NSMutableSet set];
	}
	return self;
}

- (void)dealloc
{
	[self stop];
}

- (void)setState:(AcpClientState)state
{
	if(_state == state)
		return;
	_state = state;
	[self.delegate acpClient:self didChangeState:state];
}

- (void)fail:(NSString*)message
{
	[self.delegate acpClient:self didFailWithMessage:message];
}

// ============
// = Lifecycle =
// ============

- (void)start
{
	if(_connection)
		return;

	NSString* cwd = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
	_connection = [[AcpConnection alloc] initWithCommand:_command directory:cwd];

	__weak AcpClient* weakSelf = self;
	_connection.requestHandler = ^(NSString* method, NSDictionary* params, AcpResponseHandler respond){
		[weakSelf handleRequest:method params:params respond:respond];
	};
	_connection.notificationHandler = ^(NSString* method, NSDictionary* params){
		[weakSelf handleNotification:method params:params];
	};
	_connection.terminationHandler = ^(int status, NSString* stderrTail){
		[weakSelf connectionDidTerminate:status stderr:stderrTail];
	};

	NSError* error;
	if(![_connection launch:&error])
	{
		_connection = nil;
		return [self fail:[NSString stringWithFormat:@"Could not start “%@”: %@", _command, error.localizedDescription]];
	}

	self.state = AcpClientStateStarting;
	NSDictionary* params = @{
		@"protocolVersion":    @(kProtocolVersion),
		@"clientCapabilities": @{ @"fs": @{ @"readTextFile": @YES, @"writeTextFile": @YES }, @"terminal": @NO },
		@"clientInfo":         @{ @"name": @"textmate", @"title": @"TextMate", @"version": @"2" },
	};
	[_connection sendRequest:@"initialize" params:params completion:^(id result, NSDictionary* error){
		[weakSelf didInitialize:result error:error cwd:cwd];
	}];
}

- (void)didInitialize:(NSDictionary*)result error:(NSDictionary*)error cwd:(NSString*)cwd
{
	if(error || ![result isKindOfClass:[NSDictionary class]])
		return [self abortStartup:[NSString stringWithFormat:@"The agent did not initialize: %@", error[@"message"] ?: @"no reply"]];
	if([result[@"protocolVersion"] integerValue] != kProtocolVersion)
		return [self abortStartup:[NSString stringWithFormat:@"The agent speaks ACP version %@; TextMate supports version %ld.", result[@"protocolVersion"], kProtocolVersion]];

	NSDictionary* info = result[@"agentInfo"];
	self.agentName = info[@"title"] ?: info[@"name"] ?: @"Agent";

	__weak AcpClient* weakSelf = self;
	[_connection sendRequest:@"session/new" params:@{ @"cwd": cwd, @"mcpServers": @[ ] } completion:^(id result, NSDictionary* error){
		AcpClient* strongSelf = weakSelf;
		if(!strongSelf)
			return;
		if(error || ![result[@"sessionId"] isKindOfClass:[NSString class]])
		{
			NSString* message = error[@"message"] ?: @"no session id";
			if([error[@"code"] integerValue] == -32000) // ACP auth_required
				message = [message stringByAppendingString:@" — the agent wants you to sign in: run it once in Terminal."];
			return [strongSelf abortStartup:[NSString stringWithFormat:@"The agent did not start a session: %@", message]];
		}
		strongSelf->_sessionId = result[@"sessionId"];
		strongSelf.state = AcpClientStateReady;

		NSArray* blocks = [strongSelf->_whenReady copy];
		[strongSelf->_whenReady removeAllObjects];
		for(void(^block)(void) in blocks)
			block();
	}];
}

- (void)abortStartup:(NSString*)message
{
	[_whenReady removeAllObjects];
	[self fail:message];
	[self stop];
}

- (void)connectionDidTerminate:(int)status stderr:(NSString*)stderrTail
{
	BOOL unexpected = _connection != nil;
	_connection = nil;
	_sessionId  = nil;
	[self dismissPendingInteractions];
	self.state = AcpClientStateIdle;
	if(unexpected)
	{
		NSString* tail = [stderrTail stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		[self fail:tail.length ? [NSString stringWithFormat:@"The agent exited (status %d):\n%@", status, tail] : [NSString stringWithFormat:@"The agent exited (status %d).", status]];
	}
}

- (void)stop
{
	AcpConnection* connection = _connection;
	_connection = nil; // an exit we asked for is not reported as a failure
	[connection terminate];
	_sessionId = nil;
	[self dismissPendingInteractions];
	self.state = AcpClientStateIdle;
}

- (void)dismissPendingInteractions
{
	NSArray* cancellations = [_pendingCancellations copy];
	[_pendingCancellations removeAllObjects];
	for(void(^cancel)(void) in cancellations)
		cancel();
	for(AgentDiffReview* review in [_reviews copy])
		[review dismiss];
}

// ==========
// = Prompt =
// ==========

- (void)sendPrompt:(NSString*)text includeSelection:(BOOL)includeSelection
{
	if(_state == AcpClientStatePrompting)
		return;

	NSMutableArray* blocks = [NSMutableArray arrayWithObject:@{ @"type": @"text", @"text": text }];
	AgentSelection* selection = includeSelection ? _context.currentSelection : nil;
	if(selection && !selection.isEmpty)
	{
		NSString* where = selection.startLine == selection.endLine ? [NSString stringWithFormat:@"line %lu", selection.startLine + 1] : [NSString stringWithFormat:@"lines %lu-%lu", selection.startLine + 1, selection.endLine + 1];
		[blocks addObject:@{ @"type": @"text", @"text": [NSString stringWithFormat:@"Selected text in %@ (%@):\n```\n%@\n```", selection.path, where, selection.text] }];
	}

	__weak AcpClient* weakSelf = self;
	void(^send)(void) = ^{
		AcpClient* strongSelf = weakSelf;
		if(!strongSelf || !strongSelf->_sessionId)
			return;
		strongSelf.state = AcpClientStatePrompting;
		[strongSelf->_connection sendRequest:@"session/prompt" params:@{ @"sessionId": strongSelf->_sessionId, @"prompt": blocks } completion:^(id result, NSDictionary* error){
			AcpClient* strongSelf = weakSelf;
			if(!strongSelf)
				return;
			if(strongSelf->_state == AcpClientStatePrompting)
				strongSelf.state = AcpClientStateReady;
			if(error)
				[strongSelf fail:error[@"message"] ?: @"The prompt failed"];
			else
				[strongSelf.delegate acpClient:strongSelf didFinishTurnWithStopReason:result[@"stopReason"] ?: @"end_turn"];
		}];
	};

	if(_state == AcpClientStateReady)
		return send();
	[_whenReady addObject:send];
	[self start];
}

- (void)cancelTurn
{
	if(_state != AcpClientStatePrompting || !_sessionId)
		return;
	[self dismissPendingInteractions];
	[_connection sendNotification:@"session/cancel" params:@{ @"sessionId": _sessionId }];
}

// ==============================
// = Notifications from agent   =
// ==============================

static NSString* TextOfContent (id content)
{
	if([content isKindOfClass:[NSDictionary class]] && [content[@"type"] isEqual:@"text"])
		return content[@"text"];
	return nil;
}

- (void)handleNotification:(NSString*)method params:(NSDictionary*)params
{
	if(![method isEqualToString:@"session/update"] || ![params[@"sessionId"] isEqual:_sessionId])
		return;

	NSDictionary* update = params[@"update"];
	NSString* kind = update[@"sessionUpdate"];
	if([kind isEqualToString:@"agent_message_chunk"] || [kind isEqualToString:@"agent_thought_chunk"])
	{
		if(NSString* text = TextOfContent(update[@"content"]))
			[self.delegate acpClient:self didReceiveText:text isThought:[kind isEqualToString:@"agent_thought_chunk"]];
	}
	else if([kind isEqualToString:@"tool_call"])
	{
		NSString* toolCallId = update[@"toolCallId"];
		NSString* title = update[@"title"] ?: @"Tool call";
		if(toolCallId)
			_toolCallTitles[toolCallId] = title;
		[self.delegate acpClient:self didStartToolCall:title kind:update[@"kind"]];
	}
	else if([kind isEqualToString:@"tool_call_update"])
	{
		NSString* toolCallId = update[@"toolCallId"];
		if(NSString* title = update[@"title"])
			_toolCallTitles[toolCallId] = title;
		NSString* status = update[@"status"];
		if([status isEqualToString:@"completed"] || [status isEqualToString:@"failed"])
			[self.delegate acpClient:self toolCall:_toolCallTitles[toolCallId] ?: @"Tool call" didFinishWithStatus:status];
	}
	else if([kind isEqualToString:@"plan"])
	{
		if([update[@"entries"] isKindOfClass:[NSArray class]])
			[self.delegate acpClient:self didUpdatePlan:update[@"entries"]];
	}
}

// =========================
// = Requests from agent   =
// =========================

- (void)handleRequest:(NSString*)method params:(NSDictionary*)params respond:(AcpResponseHandler)respond
{
	if([method isEqualToString:@"session/request_permission"])
		[self requestPermission:params respond:respond];
	else if([method isEqualToString:@"fs/read_text_file"])
		[self readTextFile:params respond:respond];
	else if([method isEqualToString:@"fs/write_text_file"])
		[self writeTextFile:params respond:respond];
	else
		respond(nil, @{ @"code": @(-32601), @"message": [NSString stringWithFormat:@"Method not found: %@", method] });
}

- (void)requestPermission:(NSDictionary*)params respond:(AcpResponseHandler)respond
{
	NSDictionary* toolCall = params[@"toolCall"];
	NSString* title = toolCall[@"title"] ?: _toolCallTitles[toolCall[@"toolCallId"]] ?: @"The agent wants to run a tool";
	NSArray* options = [params[@"options"] isKindOfClass:[NSArray class]] ? params[@"options"] : @[ ];

	__block BOOL answered = NO;
	void(^answer)(NSString*) = ^(NSString* optionId){
		if(answered)
			return;
		answered = YES;
		respond(@{ @"outcome": optionId ? @{ @"outcome": @"selected", @"optionId": optionId } : @{ @"outcome": @"cancelled" } }, nil);
	};
	void(^cancel)(void) = ^{ answer(nil); };
	[_pendingCancellations addObject:cancel];

	__weak AcpClient* weakSelf = self;
	[self.delegate acpClient:self requestPermissionFor:title options:options completion:^(NSString* optionId){
		if(AcpClient* strongSelf = weakSelf)
			[strongSelf->_pendingCancellations removeObject:cancel];
		answer(optionId);
	}];
}

- (BOOL)isAllowedPath:(NSString*)path
{
	if(![path isKindOfClass:[NSString class]] || !path.isAbsolutePath)
		return NO;
	NSString* standardized = path.stringByStandardizingPath;
	for(NSString* folder in _context.workspaceFolders)
	{
		NSString* root = folder.stringByStandardizingPath;
		if([standardized isEqualToString:root] || [standardized hasPrefix:[root stringByAppendingString:@"/"]])
			return YES;
	}
	return NO;
}

- (void)readTextFile:(NSDictionary*)params respond:(AcpResponseHandler)respond
{
	NSString* path = params[@"path"];
	if(![self isAllowedPath:path])
		return respond(nil, @{ @"code": @(-32602), @"message": @"TextMate only serves files inside the project folder" });

	NSString* contents = [_context contentsOfFileAtPath:path];
	if(!contents)
		return respond(nil, @{ @"code": @(-32002), @"message": [NSString stringWithFormat:@"Cannot read %@", path] });

	id line = params[@"line"], limit = params[@"limit"];
	if([line isKindOfClass:[NSNumber class]] || [limit isKindOfClass:[NSNumber class]])
	{
		NSArray* lines = [contents componentsSeparatedByString:@"\n"];
		NSUInteger from  = [line isKindOfClass:[NSNumber class]] ? MAX([line unsignedIntegerValue], 1) - 1 : 0;
		NSUInteger count = [limit isKindOfClass:[NSNumber class]] ? [limit unsignedIntegerValue] : NSUIntegerMax;
		from  = MIN(from, lines.count);
		count = MIN(count, lines.count - from);
		contents = [[lines subarrayWithRange:NSMakeRange(from, count)] componentsJoinedByString:@"\n"];
	}
	respond(@{ @"content": contents }, nil);
}

- (void)writeTextFile:(NSDictionary*)params respond:(AcpResponseHandler)respond
{
	NSString* path     = params[@"path"];
	NSString* proposed = params[@"content"];
	if(![self isAllowedPath:path] || ![proposed isKindOfClass:[NSString class]])
		return respond(nil, @{ @"code": @(-32602), @"message": @"TextMate only writes files inside the project folder" });

	NSString* original = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
	AgentDiffReview* review = [[AgentDiffReview alloc] initWithPath:path originalContents:original proposedContents:proposed title:_agentName context:_context];
	[_reviews addObject:review];

	__weak AcpClient* weakSelf = self;
	__weak AgentDiffReview* weakReview = review;
	review.completion = ^(AgentDiffReviewOutcome outcome){
		AcpClient* strongSelf = weakSelf;
		if(AgentDiffReview* strongReview = weakReview)
			[strongSelf->_reviews removeObject:strongReview];
		if(outcome != AgentDiffReviewAccepted)
			return respond(nil, @{ @"code": @(-32000), @"message": @"The user rejected this edit" });

		NSError* error;
		[NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
		if([proposed writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error])
			respond(@{ }, nil);
		else
			respond(nil, @{ @"code": @(-32603), @"message": error.localizedDescription ?: @"Write failed" });
	};
	[review show];
}
@end
