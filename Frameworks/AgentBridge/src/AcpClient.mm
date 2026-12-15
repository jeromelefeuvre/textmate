#import "AcpClient.h"
#import "AcpConnection.h"
#import "AgentEditorContext.h"
#import "AgentDiffReview.h"
#import "AcpPermissionSupport.h"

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
	NSArray<NSDictionary*>* _configOptions;
	NSDictionary* _modes;
	NSDictionary* _models;
	NSDictionary* _sessionCapabilities;
	BOOL _supportsLoadSession;
	NSString* _cwd;
	NSMutableSet<NSString*>* _userMessageIds;
	BOOL _anonymousUserMessageStarted;
}
@property (nonatomic, readwrite) AgentSessionState state;
@property (nonatomic, readwrite) NSString* agentName;
@end

@implementation AcpClient
- (NSString*)currentSessionId { return _sessionId; }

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
		_userMessageIds       = [NSMutableSet set];
	}
	return self;
}

- (void)dealloc
{
	[self stop];
}

- (void)setState:(AgentSessionState)state
{
	if(_state == state)
		return;
	_state = state;
	[self.delegate agentSession:self didChangeState:state];
}

- (void)fail:(NSString*)message
{
	[self.delegate agentSession:self didFailWithMessage:message];
}

// ============
// = Lifecycle =
// ============

- (void)start
{
	if(_connection)
		return;

	NSString* cwd = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
	BOOL isDirectory = NO;
	if(![NSFileManager.defaultManager fileExistsAtPath:cwd isDirectory:&isDirectory] || !isDirectory)
		return [_whenReady removeAllObjects], [self fail:[NSString stringWithFormat:@"The project folder no longer exists: %@\nOpen the project again from its new location.", cwd.stringByAbbreviatingWithTildeInPath]];
	_cwd = cwd;
	_connection = [[AcpConnection alloc] initWithCommand:_command directory:cwd];

	// Callbacks from a connection that has been replaced (stop, then start
	// again) are dropped: its process exiting must not end the new one.
	__weak AcpClient* weakSelf = self;
	__weak AcpConnection* weakConnection = _connection;
	_connection.requestHandler = ^(NSString* method, NSDictionary* params, AcpResponseHandler respond){
		AcpClient* strongSelf = weakSelf;
		if(strongSelf && weakConnection && strongSelf->_connection == weakConnection)
			[strongSelf handleRequest:method params:params respond:respond];
	};
	_connection.notificationHandler = ^(NSString* method, NSDictionary* params){
		AcpClient* strongSelf = weakSelf;
		if(strongSelf && weakConnection && strongSelf->_connection == weakConnection)
			[strongSelf handleNotification:method params:params];
	};
	_connection.terminationHandler = ^(int status, NSString* stderrTail){
		AcpClient* strongSelf = weakSelf;
		if(strongSelf && weakConnection && strongSelf->_connection == weakConnection)
			[strongSelf connectionDidTerminate:status stderr:stderrTail];
	};

	NSError* error;
	if(![_connection launch:&error])
	{
		_connection = nil;
		return [self fail:[NSString stringWithFormat:@"Could not start “%@”: %@", _command, error.localizedDescription]];
	}

	self.state = AgentSessionStateStarting;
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
	NSDictionary* capabilities = result[@"agentCapabilities"];
	_sessionCapabilities = [capabilities[@"sessionCapabilities"] isKindOfClass:[NSDictionary class]] ? capabilities[@"sessionCapabilities"] : @{};
	_supportsLoadSession = [capabilities[@"loadSession"] boolValue];

	__weak AcpClient* weakSelf = self;
	[_connection sendRequest:@"session/new" params:@{ @"cwd": cwd, @"mcpServers": @[ ] } completion:^(id result, NSDictionary* error){
		AcpClient* strongSelf = weakSelf;
		if(!strongSelf)
			return;
		if(error || ![result[@"sessionId"] isKindOfClass:[NSString class]])
		{
			NSString* message = error[@"message"] ?: @"no session id";
			if([strongSelf->_command containsString:@" acp"] && [strongSelf->_command containsString:@"agy"])
				message = @"Connect to Antigravity: run `agy acp --login` in a terminal, or open Antigravity.";
			else if([strongSelf->_command containsString:@"claude-agent-acp"])
				message = [message stringByAppendingString:@" — sign in to Claude: run `claude` in a terminal and use /login."];
			else if([strongSelf->_command containsString:@"codex-acp"])
				message = [message stringByAppendingString:@" — sign in to Codex: run `codex login` in a terminal."];
			else if([error[@"code"] integerValue] == -32000)
				message = [message stringByAppendingString:@" — the agent wants you to sign in: run it once in Terminal."];
			return [strongSelf abortStartup:[NSString stringWithFormat:@"The agent did not start a session: %@", message]];
		}
		strongSelf->_sessionId = result[@"sessionId"];
		strongSelf->_configOptions = [result[@"configOptions"] isKindOfClass:[NSArray class]] ? result[@"configOptions"] : @[ ];
		strongSelf->_modes = [result[@"modes"] isKindOfClass:[NSDictionary class]] ? result[@"modes"] : nil;
		strongSelf->_models = [result[@"models"] isKindOfClass:[NSDictionary class]] ? result[@"models"] : nil;
		id tier = [result[@"_meta"] isKindOfClass:[NSDictionary class]] && [result[@"_meta"][@"antigravity"] isKindOfClass:[NSDictionary class]] ? result[@"_meta"][@"antigravity"][@"tier"] : nil;
		strongSelf->_accountTier = [tier isKindOfClass:[NSDictionary class]] && [tier[@"name"] isKindOfClass:[NSString class]] ? tier : nil;
		[strongSelf notifyConfiguration];
		strongSelf.state = AgentSessionStateReady;

		NSArray* blocks = [strongSelf->_whenReady copy];
		[strongSelf->_whenReady removeAllObjects];
		for(void(^block)(void) in blocks)
			block();
		if(strongSelf->_sessionCapabilities[@"list"])
			[strongSelf refreshSessionList];
	}];
}

- (void)abortStartup:(NSString*)message
{
	[_whenReady removeAllObjects];
	[self fail:message];
	[self stop];
}

- (void)notifyConfiguration
{
	[self.delegate agentSession:self didUpdateConfiguration:_configOptions ?: @[ ] modes:_modes models:_models];
}

- (void)refreshSessionList
{
	if(!_connection || !_sessionCapabilities[@"list"]) return;
	[_connection sendRequest:@"session/list" params:@{ @"cwd": _cwd ?: NSHomeDirectory() } completion:^(id result, NSDictionary* error){
		if(error)
			return [self.delegate agentSession:self didFailWithMessage:error[@"message"] ?: @"Could not list previous sessions"];
		NSArray* sessions = [result isKindOfClass:[NSDictionary class]] && [result[@"sessions"] isKindOfClass:[NSArray class]] ? result[@"sessions"] : @[ ];
		[self.delegate agentSession:self didUpdateAvailableSessions:sessions];
	}];
}

- (void)resumeSessionWhenReady:(NSDictionary*)sessionInfo
{
	if(_state == AgentSessionStateReady)
		return [self resumeSession:sessionInfo];
	__weak AcpClient* weakSelf = self;
	[_whenReady addObject:^{
		[weakSelf resumeSession:sessionInfo];
	}];
}

- (void)resumeSession:(NSDictionary*)sessionInfo
{
	NSString* sessionId = sessionInfo[@"sessionId"];
	if(!_connection || !sessionId.length || [sessionId isEqual:_sessionId] || _state == AgentSessionStatePrompting || _state == AgentSessionStateStarting) return;
	NSString* method = _supportsLoadSession ? @"session/load" : (_sessionCapabilities[@"resume"] ? @"session/resume" : nil);
	if(!method)
		return [self fail:@"This agent cannot resume sessions."];

	NSString* previousSessionId = _sessionId;
	_sessionId = sessionId; // session/load replays updates before its response
	[_userMessageIds removeAllObjects];
	_anonymousUserMessageStarted = NO;
	self.state = AgentSessionStateStarting;
	NSDictionary* params = @{ @"sessionId": sessionId, @"cwd": _cwd ?: NSHomeDirectory(), @"mcpServers": @[ ] };
	[_connection sendRequest:method params:params completion:^(id result, NSDictionary* error){
		if(error)
		{
			self->_sessionId = previousSessionId;
			self.state = AgentSessionStateReady;
			return [self fail:error[@"message"] ?: @"Could not resume this session"];
		}
		NSDictionary* sessionState = [result isKindOfClass:[NSDictionary class]] ? result : @{};
		self->_configOptions = [sessionState[@"configOptions"] isKindOfClass:[NSArray class]] ? sessionState[@"configOptions"] : @[ ];
		self->_modes = [sessionState[@"modes"] isKindOfClass:[NSDictionary class]] ? sessionState[@"modes"] : nil;
		self->_models = [sessionState[@"models"] isKindOfClass:[NSDictionary class]] ? sessionState[@"models"] : nil;
		[self notifyConfiguration];
		self.state = AgentSessionStateReady;
		[self refreshSessionList];
	}];
}

- (void)connectionDidTerminate:(int)status stderr:(NSString*)stderrTail
{
	BOOL unexpected = _connection != nil;
	_connection = nil;
	_sessionId  = nil;
	[self dismissPendingInteractions];
	self.state = AgentSessionStateIdle;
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
	self.state = AgentSessionStateIdle;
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
	if(_state == AgentSessionStatePrompting)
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
		strongSelf.state = AgentSessionStatePrompting;
		[strongSelf->_connection sendRequest:@"session/prompt" params:@{ @"sessionId": strongSelf->_sessionId, @"prompt": blocks } completion:^(id result, NSDictionary* error){
			AcpClient* strongSelf = weakSelf;
			if(!strongSelf)
				return;
			if(strongSelf->_state == AgentSessionStatePrompting)
				strongSelf.state = AgentSessionStateReady;
			if(error)
				[strongSelf fail:error[@"message"] ?: @"The prompt failed"];
			else
				[strongSelf.delegate agentSession:strongSelf didFinishTurnWithStopReason:result[@"stopReason"] ?: @"end_turn"];
		}];
	};

	if(_state == AgentSessionStateReady)
		return send();
	[_whenReady addObject:send];
	[self start];
}

- (void)cancelTurn
{
	if(_state != AgentSessionStatePrompting || !_sessionId)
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
		_anonymousUserMessageStarted = NO;
		if(NSString* text = TextOfContent(update[@"content"]))
			[self.delegate agentSession:self didReceiveText:text isThought:[kind isEqualToString:@"agent_thought_chunk"]];
	}
	else if([kind isEqualToString:@"user_message_chunk"])
	{
		if(NSString* text = TextOfContent(update[@"content"]))
		{
			NSString* messageId = update[@"messageId"];
			BOOL hasMessageId = [messageId isKindOfClass:[NSString class]];
			BOOL first = hasMessageId ? ![_userMessageIds containsObject:messageId] : !_anonymousUserMessageStarted;
			if(hasMessageId) [_userMessageIds addObject:messageId];
			else _anonymousUserMessageStarted = YES;
			[self.delegate agentSession:self didReceiveUserText:text isFirstChunk:first];
		}
	}
	else if([kind isEqualToString:@"tool_call"])
	{
		NSString* toolCallId = update[@"toolCallId"];
		NSString* title = update[@"title"] ?: @"Tool call";
		if(toolCallId)
			_toolCallTitles[toolCallId] = title;
		[self.delegate agentSession:self didStartToolCall:title kind:update[@"kind"]];
	}
	else if([kind isEqualToString:@"tool_call_update"])
	{
		NSString* toolCallId = update[@"toolCallId"];
		if(NSString* title = update[@"title"])
			_toolCallTitles[toolCallId] = title;
		NSString* status = update[@"status"];
		if([status isEqualToString:@"completed"] || [status isEqualToString:@"failed"])
			[self.delegate agentSession:self toolCall:_toolCallTitles[toolCallId] ?: @"Tool call" didFinishWithStatus:status];
	}
	else if([kind isEqualToString:@"plan"])
	{
		if([update[@"entries"] isKindOfClass:[NSArray class]])
			[self.delegate agentSession:self didUpdatePlan:update[@"entries"]];
	}
	else if([kind isEqualToString:@"config_option_update"])
	{
		if([update[@"configOptions"] isKindOfClass:[NSArray class]])
		{
			_configOptions = update[@"configOptions"];
			[self notifyConfiguration];
		}
	}
	else if([kind isEqualToString:@"current_mode_update"])
	{
		if(_modes && [update[@"currentModeId"] isKindOfClass:[NSString class]])
		{
			NSMutableDictionary* modes = [_modes mutableCopy];
			modes[@"currentModeId"] = update[@"currentModeId"];
			_modes = modes;
			[self notifyConfiguration];
		}
	}
	else if([kind isEqualToString:@"current_model_update"])
	{
		if(_models && [update[@"currentModelId"] isKindOfClass:[NSString class]])
		{
			NSMutableDictionary* models = [_models mutableCopy];
			models[@"currentModelId"] = update[@"currentModelId"];
			_models = models;
			[self notifyConfiguration];
		}
	}
	else if([kind isEqualToString:@"session_info_update"])
	{
		if([update[@"title"] isKindOfClass:[NSString class]] && [update[@"title"] length] && [self.delegate respondsToSelector:@selector(agentSession:didUpdateTitle:)])
			[self.delegate agentSession:self didUpdateTitle:update[@"title"]];
		[self refreshSessionList];
	}
}

- (void)setConfigOption:(NSString*)configId value:(id)value
{
	if(!_sessionId || !configId.length || !value) return;
	NSDictionary* params = @{ @"sessionId": _sessionId, @"configId": configId, @"value": value };
	[_connection sendRequest:@"session/set_config_option" params:params completion:^(id result, NSDictionary* error){
		if(error) return [self fail:error[@"message"] ?: @"Could not change the agent setting"];
		if([result[@"configOptions"] isKindOfClass:[NSArray class]])
		{
			self->_configOptions = result[@"configOptions"];
			[self notifyConfiguration];
		}
	}];
}

- (void)setLegacyMode:(NSString*)modeId
{
	if(!_sessionId || !modeId.length) return;
	[_connection sendRequest:@"session/set_mode" params:@{ @"sessionId": _sessionId, @"modeId": modeId } completion:^(id result, NSDictionary* error){
		if(error) return [self fail:error[@"message"] ?: @"Could not change the agent mode"];
		NSMutableDictionary* modes = [self->_modes mutableCopy] ?: [NSMutableDictionary dictionary];
		modes[@"currentModeId"] = modeId;
		self->_modes = modes;
		[self notifyConfiguration];
	}];
}

- (void)setLegacyModel:(NSString*)modelId
{
	if(!_sessionId || !modelId.length) return;
	[_connection sendRequest:@"session/set_model" params:@{ @"sessionId": _sessionId, @"modelId": modelId } completion:^(id result, NSDictionary* error){
		if(error) return [self fail:error[@"message"] ?: @"Could not change the agent model"];
		NSMutableDictionary* models = [self->_models mutableCopy] ?: [NSMutableDictionary dictionary];
		models[@"currentModelId"] = modelId;
		self->_models = models;
		[self notifyConfiguration];
	}];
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
	void(^cancel)(void) = ^{
		if([self.delegate respondsToSelector:@selector(agentSessionDidCancelPendingPermission:)])
			[self.delegate agentSessionDidCancelPendingPermission:self];
		answer(nil);
	};
	[_pendingCancellations addObject:cancel];

	__weak AcpClient* weakSelf = self;
	if(AcpPermissionDiffs(toolCall).count && [self.delegate respondsToSelector:@selector(agentSession:requestPermissionForToolCall:title:options:completion:)])
		[self.delegate agentSession:self requestPermissionForToolCall:toolCall title:title options:options completion:^(NSString* optionId){
			if(AcpClient* strongSelf = weakSelf) [strongSelf->_pendingCancellations removeObject:cancel];
			answer(optionId);
		}];
	else [self.delegate agentSession:self requestPermissionFor:title options:options completion:^(NSString* optionId){
		if(AcpClient* strongSelf = weakSelf)
			[strongSelf->_pendingCancellations removeObject:cancel];
		answer(optionId);
	}];
}

- (void)readTextFile:(NSDictionary*)params respond:(AcpResponseHandler)respond
{
	NSString* path = [params[@"path"] isKindOfClass:[NSString class]] && [params[@"path"] isAbsolutePath] ? [_context workspacePathForPath:params[@"path"]] : nil;
	if(!path)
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
	NSString* path     = [params[@"path"] isKindOfClass:[NSString class]] && [params[@"path"] isAbsolutePath] ? [_context workspacePathForPath:params[@"path"]] : nil;
	NSString* proposed = params[@"content"];
	if(!path || ![proposed isKindOfClass:[NSString class]])
		return respond(nil, @{ @"code": @(-32602), @"message": @"TextMate only writes files inside the project folder" });

	NSString* original = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
	AgentDiffReview* review = [[AgentDiffReview alloc] initWithPath:path originalContents:original proposedContents:proposed title:_agentName context:_context];
	[_reviews addObject:review];

	__weak AcpClient* weakSelf = self;
	__weak AgentDiffReview* weakReview = review;
	review.completion = ^(AgentDiffReviewOutcome outcome){
		AcpClient* strongSelf = weakSelf;
		AgentDiffReview* strongReview = weakReview;
		if(strongSelf && strongReview)
			[strongSelf->_reviews removeObject:strongReview];
		if(outcome != AgentDiffReviewAccepted)
			return respond(nil, @{ @"code": @(-32000), @"message": @"The user rejected this edit" });

		NSError* error;
		if(AgentWriteFile(path, proposed, &error))
			respond(@{ }, nil);
		else
			respond(nil, @{ @"code": @(-32603), @"message": error.localizedDescription ?: @"Write failed" });
	};
	[review show];
}
@end
