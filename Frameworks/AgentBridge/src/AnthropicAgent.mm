#import "AnthropicAgent.h"
#import "AnthropicSupport.h"
#import "AgentEditorContext.h"
#import "AgentDiffReview.h"
#import <Preferences/Keys.h>
#import <Preferences/AgentKeychain.h>

static NSString* const kDefaultBaseURL  = @"https://api.anthropic.com";
static NSString* const kAPIVersion      = @"2026-10-21";
static NSString* const kFallbackBeta    = @"server-side-fallback-2026-07-01";
static NSString* const kDefaultModel    = @"claude-opus-5-5";
static NSInteger const kMaxTokens       = 64000;
static NSInteger const kMaxRetries      = 2;
static NSInteger const kMaxRequests     = 50;   // per user turn
static NSUInteger const kReadLineLimit  = 2000;
static NSUInteger const kListLimit      = 1000;
static NSUInteger const kSearchLimit    = 200;  // lines of grep output
static NSTimeInterval const kSearchTimeout = 30;

// Models that take server-side fallbacks in the "default" form.
static BOOL SupportsDefaultFallbacks (NSString* model)
{
	for(NSString* prefix in @[ @"claude-fable-5-2", @"claude-fable-5-1", @"claude-opus-5-5", @"claude-opus-5", @"claude-sonnet-5-5" ])
	{
		if([model isEqualToString:prefix])
			return YES;
	}
	return NO;
}

// Models before the 4.6 generation reject adaptive thinking and effort.
static BOOL SupportsAdaptiveThinking (NSString* model)
{
	for(NSString* legacy in @[ @"claude-3", @"claude-haiku-4-5", @"claude-sonnet-4-5", @"claude-sonnet-4-0", @"claude-opus-4-5", @"claude-opus-4-1", @"claude-opus-4-0", @"claude-sonnet-4-2", @"claude-opus-4-2" ])
	{
		if([model hasPrefix:legacy])
			return NO;
	}
	return YES;
}

// ANTHROPIC_BASE_URL, as honored by the official SDKs, points at a proxy or
// gateway instead of the API itself.
static NSString* CustomBaseURL ()
{
	NSString* baseURL = NSProcessInfo.processInfo.environment[@"ANTHROPIC_BASE_URL"];
	return baseURL.length ? baseURL : nil;
}

static NSDictionary* Tool (NSString* name, NSString* description, NSDictionary* properties, NSArray* required)
{
	return @{
		@"name":                  name,
		@"description":           description,
		@"eager_input_streaming": @YES,
		@"input_schema":          @{ @"type": @"object", @"properties": properties, @"required": required },
	};
}

// Gateways in front of the API may reject eager_input_streaming.
static NSArray* ToolsForBaseURL (NSArray* tools, NSString* customBaseURL)
{
	if(!customBaseURL)
		return tools;
	NSMutableArray* result = [NSMutableArray array];
	for(NSDictionary* tool in tools)
	{
		NSMutableDictionary* copy = [tool mutableCopy];
		[copy removeObjectForKey:@"eager_input_streaming"];
		[result addObject:copy];
	}
	return result;
}

static NSArray* ToolDefinitions ()
{
	static NSArray* tools = @[
		Tool(@"read_file",
			@"Read a text file in the project. Returns the editor's buffer when the file is open in TextMate, so unsaved changes are included. Call this before editing a file or answering questions about its contents.",
			@{
				@"path":   @{ @"type": @"string",  @"description": @"Path relative to the project root, or absolute inside it" },
				@"offset": @{ @"type": @"integer", @"description": @"First line to return, 1-based (default 1)" },
				@"limit":  @{ @"type": @"integer", @"description": @"Number of lines to return (default 2000)" },
			}, @[ @"path" ]),
		Tool(@"list_directory",
			@"List the entries of a directory in the project. Directories end with a slash. Call this to find your way around the project.",
			@{ @"path": @{ @"type": @"string", @"description": @"Directory relative to the project root (default: the root)" } }, @[ ]),
		Tool(@"search_files",
			@"Search file contents in the project with an extended regular expression (grep -E). Returns matching lines as path:line:text. Call this to locate definitions or usages before reading files.",
			@{
				@"pattern": @{ @"type": @"string", @"description": @"Extended regular expression" },
				@"path":    @{ @"type": @"string", @"description": @"File or directory to search, relative to the project root (default: the root)" },
				@"glob":    @{ @"type": @"string", @"description": @"Only search files whose name matches this glob, e.g. *.mm" },
			}, @[ @"pattern" ]),
		Tool(@"edit_file",
			@"Change part of an existing file by replacing old_string with new_string. old_string must match the file on disk exactly and occur once unless replace_all is set. The user reviews the change in a diff and may reject it.",
			@{
				@"path":        @{ @"type": @"string",  @"description": @"Path relative to the project root, or absolute inside it" },
				@"old_string":  @{ @"type": @"string",  @"description": @"Exact text to replace" },
				@"new_string":  @{ @"type": @"string",  @"description": @"Replacement text" },
				@"replace_all": @{ @"type": @"boolean", @"description": @"Replace every occurrence (default false)" },
			}, @[ @"path", @"old_string", @"new_string" ]),
		Tool(@"write_file",
			@"Create a file or replace its entire contents. Prefer edit_file for changes to part of an existing file. The user reviews the change in a diff and may reject it.",
			@{
				@"path":    @{ @"type": @"string", @"description": @"Path relative to the project root, or absolute inside it" },
				@"content": @{ @"type": @"string", @"description": @"Complete new contents of the file" },
			}, @[ @"path", @"content" ]),
	];
	return tools;
}

@interface AnthropicAgent () <NSURLSessionDataDelegate>
{
	AgentEditorContext* _context;
	NSURLSession* _session;

	NSMutableArray<NSDictionary*>* _messages;
	NSArray<NSDictionary*>* _messagesAtTurnStart; // restored when a turn fails or is cancelled
	NSUInteger _turn;                             // bumped to orphan callbacks of an abandoned turn
	NSInteger _requestsThisTurn;

	// The response being streamed.
	NSURLSessionDataTask* _task;
	NSData* _requestBody;
	NSString* _apiKey;
	NSString* _model;
	NSInteger _attempt;
	NSInteger _httpStatus;
	NSTimeInterval _retryAfter;
	NSMutableData* _errorBody;
	AnthropicEventStream* _stream;
	BOOL _receivedEvents;
	NSMutableDictionary<NSNumber*, NSMutableDictionary*>* _blocks;
	NSMutableDictionary<NSNumber*, NSMutableString*>* _toolInputJSON;
	NSMutableDictionary<NSString*, NSString*>* _invalidToolInput; // tool_use id -> raw input
	NSString* _stopReason;
	NSDictionary* _stopDetails;
	NSString* _streamError;

	NSMutableSet<AgentDiffReview*>* _reviews;
	NSMutableSet<NSTask*>* _searches;
}
@property (nonatomic, readwrite) AgentSessionState state;
@end

@implementation AnthropicAgent
- (instancetype)initWithContext:(AgentEditorContext*)context
{
	if(self = [super init])
	{
		_context  = context;
		_messages = [NSMutableArray array];
		_reviews  = [NSMutableSet set];
		_searches = [NSMutableSet set];
		_state    = AgentSessionStateReady;
	}
	return self;
}

- (NSString*)agentName
{
	return @"Claude";
}

- (void)setState:(AgentSessionState)state
{
	if(_state == state)
		return;
	_state = state;
	[self.delegate agentSession:self didChangeState:state];
}

- (NSURLSession*)session
{
	if(!_session)
	{
		NSURLSessionConfiguration* configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
		configuration.timeoutIntervalForRequest = 600; // idle time between bytes; the API sends pings while it thinks
		_session = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:NSOperationQueue.mainQueue];
	}
	return _session;
}

// =========
// = Turns =
// =========

- (void)sendPrompt:(NSString*)text includeSelection:(BOOL)includeSelection
{
	if(_state == AgentSessionStatePrompting)
		return;

	NSString* apiKey = AgentKeychainAnthropicAPIKey() ?: NSProcessInfo.processInfo.environment[@"ANTHROPIC_API_KEY"];
	if(!apiKey.length)
		return [self.delegate agentSession:self didFailWithMessage:@"No Anthropic API key. Add one in Settings → Agents."];

	NSString* model = [[NSUserDefaults.standardUserDefaults stringForKey:kUserDefaultsAnthropicModelKey] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	_apiKey = apiKey;
	_model  = model.length ? model : kDefaultModel;

	NSMutableArray* blocks = [NSMutableArray arrayWithObject:@{ @"type": @"text", @"text": text }];
	AgentSelection* selection = includeSelection ? _context.currentSelection : nil;
	if(selection && !selection.isEmpty)
	{
		NSString* where = selection.startLine == selection.endLine ? [NSString stringWithFormat:@"line %lu", selection.startLine + 1] : [NSString stringWithFormat:@"lines %lu-%lu", selection.startLine + 1, selection.endLine + 1];
		[blocks addObject:@{ @"type": @"text", @"text": [NSString stringWithFormat:@"Selected text in %@ (%@):\n```\n%@\n```", [self displayPath:selection.path], where, selection.text] }];
	}

	_messagesAtTurnStart = [_messages copy];
	_requestsThisTurn    = 0;
	[self appendUserContent:blocks];
	self.state = AgentSessionStatePrompting;
	[self sendRequest];
}

// A turn cut short (limit reached) leaves a user message last; the next
// prompt joins it so roles keep alternating.
- (void)appendUserContent:(NSArray*)blocks
{
	NSDictionary* last = _messages.lastObject;
	if([last[@"role"] isEqual:@"user"])
		_messages[_messages.count-1] = @{ @"role": @"user", @"content": [last[@"content"] arrayByAddingObjectsFromArray:blocks] };
	else
		[_messages addObject:@{ @"role": @"user", @"content": blocks }];
}

- (void)abandonTurn
{
	++_turn;
	[_task cancel];
	_task = nil;
	for(NSTask* search in [_searches copy])
		[search terminate];
	[_searches removeAllObjects];
	for(AgentDiffReview* review in [_reviews copy])
		[review dismiss];
	[_reviews removeAllObjects];
	if(_messagesAtTurnStart)
		_messages = [_messagesAtTurnStart mutableCopy];
	_messagesAtTurnStart = nil;
}

- (void)finishTurn:(NSString*)stopReason
{
	_messagesAtTurnStart = nil;
	self.state = AgentSessionStateReady;
	[self.delegate agentSession:self didFinishTurnWithStopReason:stopReason];
}

- (void)failTurn:(NSString*)message
{
	[self abandonTurn];
	self.state = AgentSessionStateReady;
	[self.delegate agentSession:self didFailWithMessage:message];
}

- (void)cancelTurn
{
	if(_state != AgentSessionStatePrompting)
		return;
	[self abandonTurn];
	self.state = AgentSessionStateReady;
	[self.delegate agentSession:self didFinishTurnWithStopReason:@"cancelled"];
}

- (void)stop
{
	if(_state == AgentSessionStatePrompting)
		[self abandonTurn];
	[_session invalidateAndCancel]; // the session retains its delegate until then
	_session = nil;
	self.state = AgentSessionStateReady;
}

// ============
// = Requests =
// ============

- (NSString*)systemPrompt
{
	NSArray* folders = _context.workspaceFolders;
	NSString* project = folders.count ? [NSString stringWithFormat:@"The project is at %@.", [folders componentsJoinedByString:@", "]] : @"No project folder is open.";
	return [NSString stringWithFormat:@"You are a coding assistant inside TextMate, a macOS text editor. %@\n\n"
		@"Use the tools to read and search the project before answering questions about its code. To change files, use edit_file for targeted changes and write_file for new files or complete rewrites. Each change is shown to the user as a diff that they accept or reject; when they reject one, ask what they want instead of retrying the same change. Your tools only reach files inside the project folder.\n\n"
		@"The chat pane is narrow and shows plain text: keep answers concise, and avoid Markdown headings and tables.", project];
}

- (void)sendRequest
{
	NSMutableDictionary* body = [@{
		@"model":         _model,
		@"max_tokens":    @(kMaxTokens),
		@"stream":        @YES,
		@"system":        [self systemPrompt],
		@"tools":         ToolsForBaseURL(ToolDefinitions(), CustomBaseURL()),
		@"messages":      _messages,
		@"cache_control": @{ @"type": @"ephemeral" },
	} mutableCopy];
	if(SupportsAdaptiveThinking(_model))
	{
		body[@"thinking"]      = @{ @"type": @"adaptive", @"display": @"summarized" };
		body[@"output_config"] = @{ @"effort": @"high" };
	}
	if(SupportsDefaultFallbacks(_model))
		body[@"fallbacks"] = @"default";

	NSError* error;
	_requestBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:&error];
	if(!_requestBody)
		return [self failTurn:[NSString stringWithFormat:@"Could not encode the request: %@", error.localizedDescription]];

	++_requestsThisTurn;
	[self startAttempt:0];
}

- (void)startAttempt:(NSInteger)attempt
{
	NSString* baseURL = [CustomBaseURL() ?: kDefaultBaseURL stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
	NSURL* endpoint = [NSURL URLWithString:[baseURL stringByAppendingString:@"/v1/messages"]];
	if(!endpoint)
		return [self failTurn:[NSString stringWithFormat:@"ANTHROPIC_BASE_URL is not a valid URL: %@", baseURL]];
	NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:endpoint];
	request.HTTPMethod = @"POST";
	request.HTTPBody   = _requestBody;
	[request setValue:@"application/json"  forHTTPHeaderField:@"Content-Type"];
	[request setValue:@"text/event-stream" forHTTPHeaderField:@"Accept"];
	[request setValue:_apiKey              forHTTPHeaderField:@"x-api-key"];
	[request setValue:kAPIVersion          forHTTPHeaderField:@"anthropic-version"];
	if(SupportsDefaultFallbacks(_model))
		[request setValue:kFallbackBeta forHTTPHeaderField:@"anthropic-beta"];

	_attempt          = attempt;
	_httpStatus       = 0;
	_retryAfter       = 0;
	_errorBody        = [NSMutableData data];
	_receivedEvents   = NO;
	_blocks           = [NSMutableDictionary dictionary];
	_toolInputJSON    = [NSMutableDictionary dictionary];
	_invalidToolInput = [NSMutableDictionary dictionary];
	_stopReason       = nil;
	_stopDetails      = nil;
	_streamError      = nil;

	__weak AnthropicAgent* weakSelf = self;
	_stream = [AnthropicEventStream new];
	_stream.eventHandler = ^(NSDictionary* event){
		[weakSelf handleEvent:event];
	};

	_task = [self.session dataTaskWithRequest:request];
	[_task resume];
}

- (void)retryOrFail:(NSString*)message
{
	if(_attempt >= kMaxRetries || _receivedEvents)
		return [self failTurn:message];

	NSTimeInterval delay = _retryAfter > 0 ? MIN(_retryAfter, 60) : (1 << _attempt);
	NSInteger nextAttempt = _attempt + 1;
	NSUInteger turn = _turn;
	_task = nil;
	__weak AnthropicAgent* weakSelf = self;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		AnthropicAgent* strongSelf = weakSelf;
		if(strongSelf && strongSelf->_turn == turn)
			[strongSelf startAttempt:nextAttempt];
	});
}

// ===================
// = URL session I/O =
// ===================

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask didReceiveResponse:(NSURLResponse*)response completionHandler:(void(^)(NSURLSessionResponseDisposition))completionHandler
{
	if(dataTask == _task && [response isKindOfClass:[NSHTTPURLResponse class]])
	{
		NSHTTPURLResponse* http = (NSHTTPURLResponse*)response;
		_httpStatus = http.statusCode;
		_retryAfter = [[http valueForHTTPHeaderField:@"retry-after"] doubleValue];
	}
	completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask didReceiveData:(NSData*)data
{
	if(dataTask != _task)
		return;
	if(_httpStatus == 200)
		[_stream appendData:data];
	else
		[_errorBody appendData:data];
}

- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task didCompleteWithError:(NSError*)error
{
	if(task != _task)
		return; // cancelled or superseded

	if(error)
		return [self retryOrFail:[NSString stringWithFormat:@"Could not reach the Anthropic API: %@", error.localizedDescription]];

	if(_httpStatus != 200)
	{
		NSDictionary* json = [NSJSONSerialization JSONObjectWithData:_errorBody options:0 error:nil];
		NSString* message = [json isKindOfClass:[NSDictionary class]] && [json[@"error"] isKindOfClass:[NSDictionary class]] ? json[@"error"][@"message"] : nil;
		message = message ?: [NSHTTPURLResponse localizedStringForStatusCode:_httpStatus];

		if(_httpStatus == 401)
			return [self failTurn:[NSString stringWithFormat:@"The Anthropic API rejected the API key: %@ Check it in Settings → Agents.", message]];
		if(_httpStatus == 429 || _httpStatus == 529 || _httpStatus >= 500)
			return [self retryOrFail:[NSString stringWithFormat:@"The Anthropic API is unavailable (%ld): %@", _httpStatus, message]];
		return [self failTurn:[NSString stringWithFormat:@"The Anthropic API refused the request (%ld): %@", _httpStatus, message]];
	}

	_task = nil;
	[self finishResponse];
}

// ==========
// = Stream =
// ==========

- (void)handleEvent:(NSDictionary*)event
{
	NSString* type = event[@"type"];
	_receivedEvents = YES;

	if([type isEqualToString:@"content_block_start"])
	{
		NSNumber* index = event[@"index"];
		NSDictionary* block = event[@"content_block"];
		if(![index isKindOfClass:[NSNumber class]] || ![block isKindOfClass:[NSDictionary class]])
			return;
		_blocks[index] = [block mutableCopy];
		if([block[@"type"] isEqual:@"tool_use"])
			_toolInputJSON[index] = [NSMutableString string];
	}
	else if([type isEqualToString:@"content_block_delta"])
	{
		NSNumber* index = event[@"index"];
		NSMutableDictionary* block = _blocks[index];
		NSDictionary* delta = event[@"delta"];
		NSString* deltaType = delta[@"type"];
		if(!block || ![delta isKindOfClass:[NSDictionary class]])
			return;

		if([deltaType isEqualToString:@"text_delta"] && [delta[@"text"] isKindOfClass:[NSString class]])
		{
			block[@"text"] = [(block[@"text"] ?: @"") stringByAppendingString:delta[@"text"]];
			[self.delegate agentSession:self didReceiveText:delta[@"text"] isThought:NO];
		}
		else if([deltaType isEqualToString:@"thinking_delta"] && [delta[@"thinking"] isKindOfClass:[NSString class]])
		{
			block[@"thinking"] = [(block[@"thinking"] ?: @"") stringByAppendingString:delta[@"thinking"]];
			[self.delegate agentSession:self didReceiveText:delta[@"thinking"] isThought:YES];
		}
		else if([deltaType isEqualToString:@"signature_delta"] && [delta[@"signature"] isKindOfClass:[NSString class]])
		{
			block[@"signature"] = delta[@"signature"];
		}
		else if([deltaType isEqualToString:@"input_json_delta"] && [delta[@"partial_json"] isKindOfClass:[NSString class]])
		{
			[_toolInputJSON[index] appendString:delta[@"partial_json"]];
		}
	}
	else if([type isEqualToString:@"content_block_stop"])
	{
		NSNumber* index = event[@"index"];
		NSMutableDictionary* block = _blocks[index];
		if(![block[@"type"] isEqual:@"tool_use"])
			return;

		// Eager input streaming hands over the input unvalidated: parse it
		// strictly and send back anything that is not a JSON object.
		NSString* json = _toolInputJSON[index];
		id input = json.length ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : @{ };
		if([input isKindOfClass:[NSDictionary class]])
		{
			block[@"input"] = input;
		}
		else
		{
			block[@"input"] = @{ };
			if([block[@"id"] isKindOfClass:[NSString class]])
				_invalidToolInput[block[@"id"]] = json;
		}
	}
	else if([type isEqualToString:@"message_delta"])
	{
		NSDictionary* delta = event[@"delta"];
		if([delta[@"stop_reason"] isKindOfClass:[NSString class]])
			_stopReason = delta[@"stop_reason"];
		if([delta[@"stop_details"] isKindOfClass:[NSDictionary class]])
			_stopDetails = delta[@"stop_details"];
	}
	else if([type isEqualToString:@"error"])
	{
		NSDictionary* error = event[@"error"];
		_streamError = [error isKindOfClass:[NSDictionary class]] ? (error[@"message"] ?: error[@"type"]) : @"unknown error";
	}
}

- (void)finishResponse
{
	if(_streamError)
		return [self failTurn:[NSString stringWithFormat:@"The Anthropic API stopped the response: %@", _streamError]];
	if(!_stopReason)
		return [self failTurn:@"The response from the Anthropic API ended early."];

	if([_stopReason isEqualToString:@"refusal"])
	{
		// Partial output of a declined response is not kept.
		NSString* category = [_stopDetails[@"category"] isKindOfClass:[NSString class]] ? [NSString stringWithFormat:@" (%@)", _stopDetails[@"category"]] : @"";
		return [self failTurn:[NSString stringWithFormat:@"Claude declined this request%@. The conversation is back where it was before it.", category]];
	}

	NSMutableArray* content = [NSMutableArray array];
	for(NSNumber* index in [_blocks.allKeys sortedArrayUsingSelector:@selector(compare:)])
		[content addObject:[_blocks[index] copy]];
	NSArray* history = AnthropicContentForHistory(content);

	if([_stopReason isEqualToString:@"max_tokens"])
	{
		// A tool call cut off mid-input cannot be run or replayed.
		history = [history filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"type != 'tool_use'"]];
	}

	if(history.count)
		[_messages addObject:@{ @"role": @"assistant", @"content": history }];

	if([_stopReason isEqualToString:@"tool_use"])
	{
		NSArray* toolUses = [history filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"type == 'tool_use'"]];
		if(toolUses.count)
			return [self runToolUses:toolUses index:0 results:[NSMutableArray array] turn:_turn];
	}
	else if([_stopReason isEqualToString:@"pause_turn"] && history.count)
	{
		return [self continueTurn];
	}
	[self finishTurn:_stopReason];
}

- (void)continueTurn
{
	if(_requestsThisTurn >= kMaxRequests)
		return [self finishTurn:@"max_turn_requests"];
	[self sendRequest];
}

// =========
// = Tools =
// =========

- (NSString*)displayPath:(NSString*)path
{
	// workspacePathForPath: standardizes, which turns /private/tmp into /tmp.
	for(NSString* folder in _context.workspaceFolders)
	{
		for(NSString* root in @[ folder, folder.stringByStandardizingPath ])
		{
			if([path hasPrefix:[root stringByAppendingString:@"/"]])
				return [path substringFromIndex:root.length + 1];
		}
	}
	return path;
}

- (NSString*)titleForTool:(NSString*)name input:(NSDictionary*)input
{
	NSString* path = [input[@"path"] isKindOfClass:[NSString class]] ? input[@"path"] : @".";
	if([name isEqualToString:@"read_file"])      return [NSString stringWithFormat:@"Read %@", path];
	if([name isEqualToString:@"list_directory"]) return [NSString stringWithFormat:@"List %@", path];
	if([name isEqualToString:@"search_files"])   return [NSString stringWithFormat:@"Search “%@”", input[@"pattern"] ?: @""];
	if([name isEqualToString:@"edit_file"])      return [NSString stringWithFormat:@"Edit %@", path];
	if([name isEqualToString:@"write_file"])     return [NSString stringWithFormat:@"Write %@", path];
	return name;
}

- (void)runToolUses:(NSArray<NSDictionary*>*)toolUses index:(NSUInteger)index results:(NSMutableArray*)results turn:(NSUInteger)turn
{
	if(turn != _turn)
		return;
	if(index == toolUses.count)
	{
		// All results go back in one user message.
		[self appendUserContent:results];
		return [self continueTurn];
	}

	NSDictionary* toolUse = toolUses[index];
	NSString* name  = toolUse[@"name"];
	NSDictionary* input = toolUse[@"input"];
	NSString* title = [self titleForTool:name input:input];
	[self.delegate agentSession:self didStartToolCall:title kind:name];

	__weak AnthropicAgent* weakSelf = self;
	void(^completion)(NSString*, BOOL) = ^(NSString* output, BOOL isError){
		AnthropicAgent* strongSelf = weakSelf;
		if(!strongSelf || turn != strongSelf->_turn)
			return;
		[strongSelf.delegate agentSession:strongSelf toolCall:title didFinishWithStatus:isError ? @"failed" : @"completed"];
		[results addObject:@{ @"type": @"tool_result", @"tool_use_id": toolUse[@"id"] ?: @"", @"content": output.length ? output : @"(no output)", @"is_error": @(isError) }];
		[strongSelf runToolUses:toolUses index:index + 1 results:results turn:turn];
	};

	if(NSString* raw = _invalidToolInput[toolUse[@"id"]])
	{
		NSData* json = [NSJSONSerialization dataWithJSONObject:@{ @"INVALID_JSON": raw } options:0 error:nil];
		return completion([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding], YES);
	}

	if([name isEqualToString:@"read_file"])
		[self readFile:input completion:completion];
	else if([name isEqualToString:@"list_directory"])
		[self listDirectory:input completion:completion];
	else if([name isEqualToString:@"search_files"])
		[self searchFiles:input completion:completion];
	else if([name isEqualToString:@"edit_file"])
		[self editFile:input completion:completion];
	else if([name isEqualToString:@"write_file"])
		[self writeFile:input completion:completion];
	else
		completion([NSString stringWithFormat:@"Unknown tool: %@", name], YES);
}

static NSString* StringArgument (NSDictionary* input, NSString* key, NSString** error)
{
	id value = input[key];
	if([value isKindOfClass:[NSString class]])
		return value;
	if(error && !*error)
		*error = [NSString stringWithFormat:@"Invalid input: %@ must be a string.", key];
	return nil;
}

- (NSString*)workspacePath:(NSString*)path error:(NSString**)error
{
	NSString* result = [_context workspacePathForPath:path];
	if(!result && !*error)
		*error = [NSString stringWithFormat:@"%@ is outside the project folder.", path];
	return result;
}

- (void)readFile:(NSDictionary*)input completion:(void(^)(NSString*, BOOL))completion
{
	NSString* error;
	NSString* path = StringArgument(input, @"path", &error);
	path = path ? [self workspacePath:path error:&error] : nil;
	if(error)
		return completion(error, YES);

	BOOL isDirectory = NO;
	if([NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isDirectory] && isDirectory)
		return completion([NSString stringWithFormat:@"%@ is a directory; use list_directory.", input[@"path"]], YES);

	NSString* contents = [_context contentsOfFileAtPath:path];
	if(!contents)
		return completion([NSString stringWithFormat:@"Cannot read %@: it does not exist or is not UTF-8 text.", input[@"path"]], YES);

	NSArray<NSString*>* lines = [contents componentsSeparatedByString:@"\n"];
	NSInteger offset = [input[@"offset"] isKindOfClass:[NSNumber class]] ? MAX([input[@"offset"] integerValue], 1) : 1;
	NSInteger limit  = [input[@"limit"] isKindOfClass:[NSNumber class]] ? MAX([input[@"limit"] integerValue], 1) : kReadLineLimit;
	NSUInteger from  = MIN((NSUInteger)offset - 1, lines.count);
	NSUInteger count = MIN((NSUInteger)limit, lines.count - from);
	if(from == 0 && count == lines.count)
		return completion(contents, NO);

	NSString* excerpt = [[lines subarrayWithRange:NSMakeRange(from, count)] componentsJoinedByString:@"\n"];
	completion([NSString stringWithFormat:@"[lines %lu-%lu of %lu]\n%@", from + 1, from + count, lines.count, excerpt], NO);
}

- (void)listDirectory:(NSDictionary*)input completion:(void(^)(NSString*, BOOL))completion
{
	NSString* error;
	NSString* path = input[@"path"] ? StringArgument(input, @"path", &error) : @".";
	path = path ? [self workspacePath:path error:&error] : nil;
	if(error)
		return completion(error, YES);

	NSError* fsError;
	NSArray* names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:&fsError];
	if(!names)
		return completion([NSString stringWithFormat:@"Cannot list %@: %@", input[@"path"] ?: @".", fsError.localizedDescription], YES);

	NSMutableArray* entries = [NSMutableArray array];
	for(NSString* name in [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
	{
		if([name isEqualToString:@".git"] || [name isEqualToString:@".DS_Store"])
			continue;
		BOOL isDirectory = NO;
		[NSFileManager.defaultManager fileExistsAtPath:[path stringByAppendingPathComponent:name] isDirectory:&isDirectory];
		[entries addObject:isDirectory ? [name stringByAppendingString:@"/"] : name];
	}
	if(entries.count > kListLimit)
		entries = [[[entries subarrayWithRange:NSMakeRange(0, kListLimit)] arrayByAddingObject:[NSString stringWithFormat:@"… and %lu more", entries.count - kListLimit]] mutableCopy];
	completion(entries.count ? [entries componentsJoinedByString:@"\n"] : @"(empty directory)", NO);
}

- (void)searchFiles:(NSDictionary*)input completion:(void(^)(NSString*, BOOL))completion
{
	NSString* error;
	NSString* pattern = StringArgument(input, @"pattern", &error);
	NSString* path    = input[@"path"] ? StringArgument(input, @"path", &error) : @".";
	NSString* glob    = input[@"glob"] ? StringArgument(input, @"glob", &error) : nil;
	path = path && !error ? [self workspacePath:path error:&error] : nil;
	if(error)
		return completion(error, YES);

	// Arguments go to grep directly, never through a shell.
	NSMutableArray* arguments = [NSMutableArray arrayWithObjects:@"-rnIE", @"--exclude-dir=.git", nil];
	if(glob.length)
		[arguments addObject:[@"--include=" stringByAppendingString:glob]];
	[arguments addObjectsFromArray:@[ @"-e", pattern, @"--", path ]];

	NSTask* task = [NSTask new];
	task.executableURL  = [NSURL fileURLWithPath:@"/usr/bin/grep"];
	task.arguments      = arguments;
	task.standardOutput = [NSPipe pipe];
	task.standardError  = [NSPipe pipe];

	NSError* launchError;
	if(![task launchAndReturnError:&launchError])
		return completion([NSString stringWithFormat:@"Could not run grep: %@", launchError.localizedDescription], YES);
	[_searches addObject:task];

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSearchTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if(task.isRunning)
			[task terminate];
	});

	NSString* prefix = [path stringByAppendingString:@"/"];
	NSString* root   = [_context.workspaceFolders.firstObject stringByAppendingString:@"/"];
	__weak AnthropicAgent* weakSelf = self;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		// Both pipes at once: a full stderr pipe would otherwise block grep
		// while we wait for stdout to end.
		__block NSData* errors = nil;
		dispatch_group_t group = dispatch_group_create();
		dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
			errors = [[task.standardError fileHandleForReading] readDataToEndOfFile];
		});
		NSData* output = [[task.standardOutput fileHandleForReading] readDataToEndOfFile];
		dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
		[task waitUntilExit];
		dispatch_async(dispatch_get_main_queue(), ^{
			AnthropicAgent* strongSelf = weakSelf;
			if(!strongSelf || ![strongSelf->_searches containsObject:task])
				return; // turn abandoned
			[strongSelf->_searches removeObject:task];

			if(task.terminationReason == NSTaskTerminationReasonUncaughtSignal)
				return completion(@"The search took too long and was stopped. Narrow it with path or glob.", YES);
			if(task.terminationStatus == 1)
				return completion(@"No matches.", NO);
			if(task.terminationStatus != 0)
			{
				// Unreadable files make grep exit 2 even when it found matches.
				if(output.length == 0)
				{
					NSString* message = [[NSString alloc] initWithData:errors encoding:NSUTF8StringEncoding] ?: @"";
					if(message.length > 2000)
						message = [[message substringToIndex:2000] stringByAppendingString:@"…"];
					return completion([NSString stringWithFormat:@"grep failed: %@", message], YES);
				}
			}

			NSString* text = [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] ?: @"";
			NSMutableArray* lines = [NSMutableArray array];
			for(NSString* line in [text componentsSeparatedByString:@"\n"])
			{
				if(!line.length)
					continue;
				if([line hasPrefix:root])
					[lines addObject:[line substringFromIndex:root.length]];
				else if([line hasPrefix:prefix])
					[lines addObject:[line substringFromIndex:prefix.length]];
				else
					[lines addObject:line];
			}
			NSUInteger total = lines.count;
			if(total > kSearchLimit)
			{
				[lines removeObjectsInRange:NSMakeRange(kSearchLimit, total - kSearchLimit)];
				[lines addObject:[NSString stringWithFormat:@"… %lu more matching lines; narrow the search.", total - kSearchLimit]];
			}
			completion([lines componentsJoinedByString:@"\n"], NO);
		});
	});
}

- (void)editFile:(NSDictionary*)input completion:(void(^)(NSString*, BOOL))completion
{
	NSString* error;
	NSString* path      = StringArgument(input, @"path", &error);
	NSString* oldString = StringArgument(input, @"old_string", &error);
	NSString* newString = StringArgument(input, @"new_string", &error);
	path = path && !error ? [self workspacePath:path error:&error] : nil;
	if(error)
		return completion(error, YES);

	NSString* original = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
	if(!original)
		return completion([NSString stringWithFormat:@"%@ does not exist or is not UTF-8 text; use write_file to create it.", input[@"path"]], YES);

	NSString* proposed = AnthropicApplyEdit(original, oldString, newString, [input[@"replace_all"] boolValue], &error);
	if(!proposed)
	{
		if([_context hasUnsavedChangesAtPath:path])
			error = [error stringByAppendingString:@" Note: the file has unsaved changes in TextMate; edits apply to the version on disk."];
		return completion(error, YES);
	}
	[self reviewChangeAtPath:path original:original proposed:proposed completion:completion];
}

- (void)writeFile:(NSDictionary*)input completion:(void(^)(NSString*, BOOL))completion
{
	NSString* error;
	NSString* path    = StringArgument(input, @"path", &error);
	NSString* content = StringArgument(input, @"content", &error);
	path = path && !error ? [self workspacePath:path error:&error] : nil;
	if(error)
		return completion(error, YES);

	NSString* original = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
	[self reviewChangeAtPath:path original:original proposed:content completion:completion];
}

- (void)reviewChangeAtPath:(NSString*)path original:(NSString*)original proposed:(NSString*)proposed completion:(void(^)(NSString*, BOOL))completion
{
	if([original isEqualToString:proposed])
		return completion(@"The file already has this content; nothing to change.", NO);

	AgentDiffReview* review = [[AgentDiffReview alloc] initWithPath:path originalContents:original proposedContents:proposed title:self.agentName context:_context];
	[_reviews addObject:review];

	__weak AnthropicAgent* weakSelf = self;
	__weak AgentDiffReview* weakReview = review;
	NSString* displayPath = [self displayPath:path];
	review.completion = ^(AgentDiffReviewOutcome outcome){
		AnthropicAgent* strongSelf = weakSelf;
		AgentDiffReview* strongReview = weakReview;
		if(strongSelf && strongReview)
			[strongSelf->_reviews removeObject:strongReview];
		if(outcome != AgentDiffReviewAccepted)
			return completion([NSString stringWithFormat:@"The user rejected the change to %@. Ask them what they want instead of retrying it.", displayPath], YES);

		NSError* error;
		if(AgentWriteFile(path, proposed, &error))
			completion([NSString stringWithFormat:@"The user accepted the change; %@ is saved.", displayPath], NO);
		else
			completion([NSString stringWithFormat:@"Writing %@ failed: %@", displayPath, error.localizedDescription], YES);
	};
	[review show];
}
@end
