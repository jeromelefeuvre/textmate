#import "ClaudeIDEServer.h"
#include <fcntl.h>
#import "AgentEditorContext.h"
#import "AgentDiffReview.h"
#import <Network/Network.h>
#import <os/log.h>
#include <libproc.h>

static char const* const kAuthHeader = "X-Claude-Code-Ide-Authorization";
static NSString* const kIDEName      = @"TextMate";

static os_log_t Log ()
{
	static os_log_t log = os_log_create("com.macromates.TextMate", "ClaudeIDEServer");
	return log;
}

@interface ClaudeIDEServer () <AgentEditorContextObserver>
{
	AgentEditorContext* _context;
	NSString* _lockDirectory;
	NSString* _lockFilePath;
	NSString* _authToken;
	nw_listener_t _listener;
	NSMutableArray<nw_connection_t>* _connections;
	NSMutableDictionary<NSString*, AgentDiffReview*>* _reviews;           // keyed by tab_name
	NSMutableDictionary<NSString*, nw_connection_t>* _reviewConnections; // connection waiting for each review
}
@end

@implementation ClaudeIDEServer
- (instancetype)initWithContext:(AgentEditorContext*)context lockDirectory:(NSString*)lockDirectory
{
	if(self = [super init])
	{
		_context       = context;
		_lockDirectory = lockDirectory;
		_authToken     = NSUUID.UUID.UUIDString.lowercaseString;
		_connections   = [NSMutableArray array];
		_reviews       = [NSMutableDictionary dictionary];
		_reviewConnections = [NSMutableDictionary dictionary];
	}
	return self;
}

- (void)dealloc
{
	[self stop];
}

- (void)start
{
	if(_listener)
		return;

	nw_protocol_options_t ws = nw_ws_create_options(nw_ws_version_13);
	nw_ws_options_set_auto_reply_ping(ws, true);
	nw_ws_options_add_subprotocol(ws, "mcp");

	NSString* expectedToken = _authToken;
	nw_ws_options_set_client_request_handler(ws, dispatch_get_main_queue(), ^nw_ws_response_t(nw_ws_request_t request){
		__block BOOL authorized = NO;
		nw_ws_request_enumerate_additional_headers(request, ^bool(char const* name, char const* value){
			if(strcasecmp(name, kAuthHeader) == 0 && [expectedToken isEqualToString:@(value)])
				authorized = YES;
			return true;
		});
		if(!authorized)
			os_log_error(Log(), "Rejected WebSocket client without a valid %{public}s header", kAuthHeader);
		return nw_ws_response_create(authorized ? nw_ws_response_status_accept : nw_ws_response_status_reject, authorized ? "mcp" : NULL);
	});

	nw_parameters_t parameters = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
	nw_protocol_stack_prepend_application_protocol(nw_parameters_copy_default_protocol_stack(parameters), ws);
	nw_parameters_set_local_endpoint(parameters, nw_endpoint_create_host("127.0.0.1", "0"));

	_listener = nw_listener_create(parameters);
	nw_listener_set_queue(_listener, dispatch_get_main_queue());

	__weak ClaudeIDEServer* weakSelf = self;
	nw_listener_set_state_changed_handler(_listener, ^(nw_listener_state_t state, nw_error_t error){
		if(state == nw_listener_state_ready)
			[weakSelf listenerDidBecomeReady];
		else if(state == nw_listener_state_failed)
			os_log_error(Log(), "Listener failed: %{public}@", error);
	});
	nw_listener_set_new_connection_handler(_listener, ^(nw_connection_t connection){
		[weakSelf acceptConnection:connection];
	});
	nw_listener_start(_listener);

	[_context addObserver:self];
}

- (void)stop
{
	[_context removeObserver:self];

	for(AgentDiffReview* review in _reviews.allValues)
		[review dismiss];
	[_reviews removeAllObjects];
	[_reviewConnections removeAllObjects];

	for(nw_connection_t connection in [_connections copy])
		nw_connection_cancel(connection);
	[_connections removeAllObjects];

	if(_listener)
	{
		nw_listener_cancel(_listener);
		_listener = nil;
	}
	[self removeLockFile];
}

- (uint16_t)port
{
	return _lockFilePath && _listener ? nw_listener_get_port(_listener) : 0;
}

- (void)listenerDidBecomeReady
{
	_lockFilePath = [_lockDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"%u.lock", nw_listener_get_port(_listener)]];
	os_log_info(Log(), "Listening, lock file %{public}@", _lockFilePath);
	[self writeLockFile];
}

// =============
// = Lock file =
// =============

- (void)writeLockFile
{
	if(!_lockFilePath)
		return;
	if(_context.workspaceFolders.count == 0)
		return [self removeLockFile];

	NSDictionary* lock = @{
		@"pid":              @(getpid()),
		@"workspaceFolders": _context.workspaceFolders,
		@"ideName":          kIDEName,
		@"transport":        @"ws",
		@"runningInWindows": @NO,
		@"authToken":        _authToken,
	};
	[NSFileManager.defaultManager createDirectoryAtPath:_lockDirectory withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
	NSData* data = [NSJSONSerialization dataWithJSONObject:lock options:NSJSONWritingWithoutEscapingSlashes error:nil];

	// The file holds the auth token and the directory may be readable by
	// others (Claude Code creates it 0755): it is private from the start,
	// then renamed into place, as for Gemini's discovery file.
	NSString* temporary = [_lockDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.tmp", NSUUID.UUID.UUIDString]];
	int fd = open(temporary.fileSystemRepresentation, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC, 0600);
	if(fd == -1)
		return (void)os_log_error(Log(), "Cannot create %{public}@: %{errno}d", temporary, errno);
	BOOL written = write(fd, data.bytes, data.length) == (ssize_t)data.length;
	close(fd);
	if(!written || rename(temporary.fileSystemRepresentation, _lockFilePath.fileSystemRepresentation) != 0)
	{
		unlink(temporary.fileSystemRepresentation);
		return (void)os_log_error(Log(), "Failed to write %{public}@", _lockFilePath);
	}
}

- (void)removeLockFile
{
	if(_lockFilePath)
		unlink(_lockFilePath.fileSystemRepresentation);
}

+ (void)removeStaleLockFilesInDirectory:(NSString*)lockDirectory
{
	for(NSString* name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:lockDirectory error:nil])
	{
		if(![name.pathExtension isEqualToString:@"lock"])
			continue;

		NSString* path = [lockDirectory stringByAppendingPathComponent:name];
		NSData* data = [NSData dataWithContentsOfFile:path];
		NSDictionary* lock = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
		if(![lock isKindOfClass:[NSDictionary class]] || ![lock[@"ideName"] isEqual:kIDEName])
			continue;

		pid_t pid = [lock[@"pid"] intValue];
		if(pid == getpid())
			continue;

		// Alive and still a TextMate process (pid not reused): leave it alone.
		char buf[PROC_PIDPATHINFO_MAXSIZE];
		if(pid > 0 && proc_pidpath(pid, buf, sizeof(buf)) > 0 && [@(buf).lastPathComponent isEqualToString:@"TextMate"])
			continue;

		os_log_info(Log(), "Removing stale lock file %{public}@", path);
		unlink(path.fileSystemRepresentation);
	}
}

// ===========================
// = Editor context observer =
// ===========================

- (void)editorContextDidChangeWorkspaceFolders:(AgentEditorContext*)context
{
	[self writeLockFile];
}

- (void)editorContextDidChangeSelection:(AgentEditorContext*)context
{
	if(_connections.count)
		[self sendSelection];
}

- (void)sendSelection
{
	AgentSelection* selection = _context.currentSelection;
	if(!selection)
		return;

	[self broadcastNotification:@"selection_changed" params:@{
		@"text":     selection.text,
		@"filePath": selection.path,
		@"fileUrl":  [NSURL fileURLWithPath:selection.path].absoluteString,
		@"selection": @{
			@"start":   @{ @"line": @(selection.startLine), @"character": @(selection.startCharacter) },
			@"end":     @{ @"line": @(selection.endLine),   @"character": @(selection.endCharacter) },
			@"isEmpty": @(selection.isEmpty),
		},
	}];
}

// ===============
// = Connections =
// ===============

- (void)acceptConnection:(nw_connection_t)connection
{
	[_connections addObject:connection];
	nw_connection_set_queue(connection, dispatch_get_main_queue());

	__weak ClaudeIDEServer* weakSelf = self;
	nw_connection_set_state_changed_handler(connection, ^(nw_connection_state_t state, nw_error_t error){
		if(state == nw_connection_state_failed || state == nw_connection_state_cancelled)
			[weakSelf connectionDidClose:connection];
	});
	nw_connection_start(connection);
	[self receiveOn:connection];
}

- (void)connectionDidClose:(nw_connection_t)connection
{
	if(![_connections containsObject:connection])
		return;
	[_connections removeObject:connection];
	os_log_info(Log(), "Client disconnected");

	// Reviews requested over this connection can no longer be answered.
	for(NSString* tabName in _reviewConnections.allKeys)
	{
		if(_reviewConnections[tabName] == connection)
			[_reviews[tabName] dismiss];
	}
}

- (void)receiveOn:(nw_connection_t)connection
{
	__weak ClaudeIDEServer* weakSelf = self;
	nw_connection_receive_message(connection, ^(dispatch_data_t content, nw_content_context_t context, bool isComplete, nw_error_t error){
		ClaudeIDEServer* strongSelf = weakSelf;
		if(!strongSelf)
			return;
		if(error)
			return (void)nw_connection_cancel(connection);

		nw_protocol_metadata_t metadata = context ? nw_content_context_copy_protocol_metadata(context, nw_protocol_copy_ws_definition()) : nil;
		nw_ws_opcode_t opcode = metadata ? nw_ws_metadata_get_opcode(metadata) : nw_ws_opcode_invalid;
		if(opcode == nw_ws_opcode_close)
			return (void)nw_connection_cancel(connection);

		if(content && (opcode == nw_ws_opcode_text || opcode == nw_ws_opcode_binary))
		{
			if(id message = [NSJSONSerialization JSONObjectWithData:(NSData*)content options:0 error:nil])
				[strongSelf handleMessage:message from:connection];
		}
		[strongSelf receiveOn:connection];
	});
}

- (void)send:(NSDictionary*)message to:(nw_connection_t)connection
{
	NSData* data = [NSJSONSerialization dataWithJSONObject:message options:NSJSONWritingWithoutEscapingSlashes error:nil];
	if(!data)
		return;

	nw_protocol_metadata_t metadata = nw_ws_create_metadata(nw_ws_opcode_text);
	nw_content_context_t context = nw_content_context_create("mcp");
	nw_content_context_set_metadata_for_protocol(context, metadata);
	dispatch_data_t payload = dispatch_data_create(data.bytes, data.length, dispatch_get_main_queue(), DISPATCH_DATA_DESTRUCTOR_DEFAULT);
	nw_connection_send(connection, payload, context, true, ^(nw_error_t error){
		if(error)
			os_log_error(Log(), "Send failed: %{public}@", error);
	});
}

- (void)broadcastNotification:(NSString*)method params:(NSDictionary*)params
{
	for(nw_connection_t connection in [_connections copy])
		[self send:@{ @"jsonrpc": @"2.0", @"method": method, @"params": params } to:connection];
}

- (void)respondTo:(id)requestId on:(nw_connection_t)connection result:(NSDictionary*)result
{
	[self send:@{ @"jsonrpc": @"2.0", @"id": requestId, @"result": result } to:connection];
}

- (void)respondTo:(id)requestId on:(nw_connection_t)connection texts:(NSArray<NSString*>*)texts
{
	NSMutableArray* content = [NSMutableArray array];
	for(NSString* text in texts)
		[content addObject:@{ @"type": @"text", @"text": text }];
	[self respondTo:requestId on:connection result:@{ @"content": content }];
}

// =======
// = MCP =
// =======

- (NSArray*)toolDefinitions
{
	auto schema = ^NSDictionary*(NSDictionary* properties, NSArray* required){
		return @{ @"type": @"object", @"properties": properties, @"required": required };
	};
	NSDictionary* string = @{ @"type": @"string" };
	return @[
		@{ @"name": @"openDiff",         @"description": @"Show a proposed edit and wait for the user to accept or reject it", @"inputSchema": schema(@{ @"old_file_path": string, @"new_file_path": string, @"new_file_contents": string, @"tab_name": string }, @[ @"old_file_path", @"new_file_path", @"new_file_contents", @"tab_name" ]) },
		@{ @"name": @"close_tab",        @"description": @"Close a diff opened by openDiff", @"inputSchema": schema(@{ @"tab_name": string }, @[ @"tab_name" ]) },
		@{ @"name": @"closeAllDiffTabs", @"description": @"Close every diff opened by openDiff", @"inputSchema": schema(@{ }, @[ ]) },
		@{ @"name": @"getDiagnostics",   @"description": @"TextMate has no diagnostics; always returns an empty list", @"inputSchema": schema(@{ @"uri": string }, @[ ]) },
	];
}

- (void)handleMessage:(NSDictionary*)message from:(nw_connection_t)connection
{
	if(![message isKindOfClass:[NSDictionary class]])
		return;

	NSString* method     = [message[@"method"] isKindOfClass:[NSString class]] ? message[@"method"] : nil;
	id requestId         = message[@"id"];
	NSDictionary* params = [message[@"params"] isKindOfClass:[NSDictionary class]] ? message[@"params"] : @{ };

	if(!requestId) // notification
	{
		if([method isEqualToString:@"ide_connected"])
		{
			os_log_info(Log(), "Claude Code connected (pid %{public}@)", params[@"pid"]);
			[self sendSelection];
		}
		return;
	}

	if([method isEqualToString:@"initialize"])
	{
		[self respondTo:requestId on:connection result:@{
			@"protocolVersion": params[@"protocolVersion"] ?: @"2025-06-18",
			@"capabilities":    @{ @"tools": @{ @"listChanged": @YES } },
			@"serverInfo":      @{ @"name": kIDEName, @"version": @"1.0" },
		}];
	}
	else if([method isEqualToString:@"ping"])
	{
		[self respondTo:requestId on:connection result:@{ }];
	}
	else if([method isEqualToString:@"tools/list"])
	{
		[self respondTo:requestId on:connection result:@{ @"tools": [self toolDefinitions] }];
	}
	else if([method isEqualToString:@"tools/call"])
	{
		[self callTool:params[@"name"] arguments:params[@"arguments"] requestId:requestId on:connection];
	}
	else
	{
		[self send:@{ @"jsonrpc": @"2.0", @"id": requestId, @"error": @{ @"code": @(-32601), @"message": [NSString stringWithFormat:@"Method not found: %@", method] } } to:connection];
	}
}

- (void)callTool:(NSString*)name arguments:(NSDictionary*)arguments requestId:(id)requestId on:(nw_connection_t)connection
{
	// The client's JSON is not trusted to have the expected types.
	if(![arguments isKindOfClass:[NSDictionary class]])
		arguments = @{ };
	if(![name isKindOfClass:[NSString class]])
		name = @"";
	if([name isEqualToString:@"getDiagnostics"])
	{
		[self respondTo:requestId on:connection texts:@[ @"[]" ]];
	}
	else if([name isEqualToString:@"openDiff"])
	{
		[self openDiff:arguments requestId:requestId on:connection];
	}
	else if([name isEqualToString:@"close_tab"])
	{
		NSString* tabName = arguments[@"tab_name"];
		if([tabName isKindOfClass:[NSString class]])
			[_reviews[tabName] dismiss];
		[self respondTo:requestId on:connection texts:@[ @"TAB_CLOSED" ]];
	}
	else if([name isEqualToString:@"closeAllDiffTabs"])
	{
		for(AgentDiffReview* review in _reviews.allValues)
			[review dismiss];
		[self respondTo:requestId on:connection texts:@[ @"OK" ]];
	}
	else
	{
		[self respondTo:requestId on:connection result:@{ @"content": @[ @{ @"type": @"text", @"text": [NSString stringWithFormat:@"Unknown tool: %@", name] } ], @"isError": @YES }];
	}
}

- (void)openDiff:(NSDictionary*)arguments requestId:(id)requestId on:(nw_connection_t)connection
{
	id (^string)(NSString*) = ^id(NSString* key){
		id value = arguments[key];
		return [value isKindOfClass:[NSString class]] && [value length] ? value : nil;
	};
	NSString* oldPath  = string(@"old_file_path");
	NSString* path     = string(@"new_file_path") ?: oldPath;
	NSString* proposed = [arguments[@"new_file_contents"] isKindOfClass:[NSString class]] ? arguments[@"new_file_contents"] : nil;
	NSString* tabName  = string(@"tab_name") ?: path.lastPathComponent ?: @"diff";
	if(!path || !proposed)
		return [self respondTo:requestId on:connection result:@{ @"content": @[ @{ @"type": @"text", @"text": @"openDiff needs new_file_path (or old_file_path) and new_file_contents as strings" } ], @"isError": @YES }];

	[_reviews[tabName] dismiss];
	if(self.diffHandler)
		self.diffHandler();

	// A file outside the project (or a link leaving it) is confirmed first,
	// as for Gemini. Claude gets DIFF_REJECTED when the user declines.
	if(![path isKindOfClass:[NSString class]] || ![_context workspacePathForPath:path])
	{
		NSWindow* window = _context.window;
		if(!window || ![path isKindOfClass:[NSString class]])
			return [self respondTo:requestId on:connection texts:@[ @"DIFF_REJECTED", tabName ]];

		NSAlert* alert = [NSAlert new];
		alert.alertStyle      = NSAlertStyleWarning;
		alert.messageText     = @"Claude wants to edit a file outside this project";
		alert.informativeText = [NSString stringWithFormat:@"%@\n\nReview this change only if you intended to edit a file in another project.", path.stringByAbbreviatingWithTildeInPath];
		[alert addButtonWithTitle:@"Review Change"];
		[alert addButtonWithTitle:@"Cancel"];
		__weak ClaudeIDEServer* weakSelf = self;
		[alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse response){
			ClaudeIDEServer* strongSelf = weakSelf;
			if(!strongSelf)
				return;
			if(response == NSAlertFirstButtonReturn)
				[strongSelf presentDiffAtPath:path originalPath:oldPath proposed:proposed tabName:tabName requestId:requestId on:connection];
			else
				[strongSelf respondTo:requestId on:connection texts:@[ @"DIFF_REJECTED", tabName ]];
		}];
		return;
	}
	[self presentDiffAtPath:path originalPath:oldPath proposed:proposed tabName:tabName requestId:requestId on:connection];
}

- (void)presentDiffAtPath:(NSString*)path originalPath:(NSString*)oldPath proposed:(NSString*)proposed tabName:(NSString*)tabName requestId:(id)requestId on:(nw_connection_t)connection
{
	// Claude computed its edit against the file on disk, so that is the original.
	NSString* original = [NSString stringWithContentsOfFile:oldPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
	AgentDiffReview* review = [[AgentDiffReview alloc] initWithPath:path originalContents:original proposedContents:proposed title:@"Claude" context:_context];

	__weak ClaudeIDEServer* weakSelf = self;
	__weak AgentDiffReview* weakReview = review;
	review.completion = ^(AgentDiffReviewOutcome outcome){
		ClaudeIDEServer* strongSelf = weakSelf;
		if(!strongSelf)
			return;
		if(strongSelf->_reviews[tabName] == weakReview)
		{
			[strongSelf->_reviews removeObjectForKey:tabName];
			[strongSelf->_reviewConnections removeObjectForKey:tabName];
		}

		switch(outcome)
		{
			case AgentDiffReviewAccepted:  [strongSelf respondTo:requestId on:connection texts:@[ @"FILE_SAVED", proposed ]]; break;
			case AgentDiffReviewRejected:  [strongSelf respondTo:requestId on:connection texts:@[ @"DIFF_REJECTED", tabName ]]; break;
			case AgentDiffReviewDismissed: [strongSelf respondTo:requestId on:connection texts:@[ @"TAB_CLOSED" ]]; break;
		}
	};
	_reviews[tabName]           = review;
	_reviewConnections[tabName] = connection;
	[review show];
}
@end
