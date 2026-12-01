#import "AgentTerminalView.h"
#import "AgentPty.h"
#import <WebKit/WebKit.h>
#import <settings/settings.h>
#import <ns/ns.h>
#import <os/log.h>

// WKUserContentController retains its handlers; this breaks the cycle.
@interface AgentTerminalMessageProxy : NSObject <WKScriptMessageHandler>
@property (nonatomic, weak) id <WKScriptMessageHandler> target;
@end

@implementation AgentTerminalMessageProxy
- (void)userContentController:(WKUserContentController*)controller didReceiveScriptMessage:(WKScriptMessage*)message
{
	[self.target userContentController:controller didReceiveScriptMessage:message];
}
@end

static NSString* HexColor (NSColor* color)
{
	NSColor* rgb = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.blackColor;
	return [NSString stringWithFormat:@"#%02x%02x%02x", (int)round(rgb.redComponent * 255), (int)round(rgb.greenComponent * 255), (int)round(rgb.blueComponent * 255)];
}

@interface AgentTerminalView () <WKScriptMessageHandler, WKNavigationDelegate>
{
	NSString* _command;
	NSString* _directory;
	NSDictionary<NSString*, NSString*>*(^_environmentProvider)(void);

	WKWebView* _webView;
	AgentPty* _pty;
	BOOL _pageReady;
	BOOL _exited;
	BOOL _wantsFocus;
	NSMutableString* _pendingPaste; // sent once the agent has had time to start
	unsigned short _columns;
	unsigned short _rows;

	NSMutableData* _pendingOutput; // output batched until the next run loop pass
}
@end

@implementation AgentTerminalView
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory environmentProvider:(NSDictionary<NSString*, NSString*>*(^)(void))environmentProvider
{
	if(self = [super initWithFrame:NSZeroRect])
	{
		_command     = command;
		_directory   = directory;
		_environmentProvider = [environmentProvider copy];

		AgentTerminalMessageProxy* proxy = [AgentTerminalMessageProxy new];
		proxy.target = self;

		WKWebViewConfiguration* configuration = [WKWebViewConfiguration new];
		[configuration.userContentController addScriptMessageHandler:proxy name:@"terminal"];
		configuration.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;

		_webView = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:configuration];
		_webView.navigationDelegate = self;
		_webView.translatesAutoresizingMaskIntoConstraints = NO;
		[_webView setValue:@NO forKey:@"drawsBackground"]; // no white flash before the page paints
		[self addSubview:_webView];
		[NSLayoutConstraint activateConstraints:@[
			[_webView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
			[_webView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
			[_webView.topAnchor constraintEqualToAnchor:self.topAnchor],
			[_webView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
		]];

		NSURL* page = [NSBundle.mainBundle URLForResource:@"terminal" withExtension:@"html" subdirectory:@"AgentTerminal"];
		if(page)
			[_webView loadFileURL:page allowingReadAccessToURL:page.URLByDeletingLastPathComponent];
		else
			os_log_error(OS_LOG_DEFAULT, "AgentTerminal/terminal.html is missing from the application bundle");
	}
	return self;
}

- (void)dealloc
{
	[_pty terminate];
	[_webView.configuration.userContentController removeScriptMessageHandlerForName:@"terminal"];
}

- (BOOL)isRunning
{
	return _pty.isRunning;
}

- (void)terminate
{
	[_pty terminate];
	_pty = nil;
}

- (void)pasteText:(NSString*)text
{
	if(!text.length)
		return;
	if(!_pageReady || !_pty.isRunning)
	{
		if(!_pendingPaste)
			_pendingPaste = [NSMutableString string];
		[_pendingPaste appendString:text];
		return;
	}
	NSData* json = [NSJSONSerialization dataWithJSONObject:@[ text ] options:0 error:nil];
	NSString* array = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
	[_webView evaluateJavaScript:[NSString stringWithFormat:@"tmPaste(%@[0])", array] completionHandler:nil];
}

// An agent starting up (its prompt not drawn yet) can drop early input.
- (void)flushPendingPasteAfterDelay
{
	if(!_pendingPaste.length)
		return;
	__weak AgentTerminalView* weakSelf = self;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		AgentTerminalView* strongSelf = weakSelf;
		if(!strongSelf || !strongSelf->_pendingPaste.length || !strongSelf->_pageReady || !strongSelf->_pty.isRunning)
			return;
		NSString* text = [strongSelf->_pendingPaste copy];
		strongSelf->_pendingPaste = nil;
		[strongSelf pasteText:text];
	});
}

- (void)focus
{
	if(!_pageReady)
	{
		_wantsFocus = YES;
		return;
	}
	[self.window makeFirstResponder:_webView];
	[_webView evaluateJavaScript:@"tmFocus()" completionHandler:nil];
}

// ==============
// = Appearance =
// ==============

- (NSDictionary*)configuration
{
	settings_t const settings = settings_for_path(to_s(_directory));
	NSString* name = to_ns(settings.get(kSettingsFontNameKey, NULL_STR));
	CGFloat size   = settings.get(kSettingsFontSizeKey, 12);
	NSFont* font   = name ? [NSFont fontWithName:name size:size] : nil;

	__block NSDictionary* theme;
	[self.effectiveAppearance performAsCurrentDrawingAppearance:^{
		theme = @{
			@"background":          HexColor(NSColor.textBackgroundColor),
			@"foreground":          HexColor(NSColor.textColor),
			@"cursor":              HexColor(NSColor.textColor),
			@"selectionBackground": HexColor(NSColor.selectedTextBackgroundColor),
		};
	}];

	NSString* family = font.familyName ? [NSString stringWithFormat:@"\"%@\", ui-monospace, Menlo, monospace", font.familyName] : @"ui-monospace, Menlo, monospace";
	return @{ @"fontFamily": family, @"fontSize": @(size), @"theme": theme };
}

- (void)sendConfiguration
{
	NSData* json = [NSJSONSerialization dataWithJSONObject:[self configuration] options:0 error:nil];
	NSString* script = [NSString stringWithFormat:@"tmConfigure(%@)", [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding]];
	[_webView evaluateJavaScript:script completionHandler:nil];
}

- (void)viewDidChangeEffectiveAppearance
{
	[super viewDidChangeEffectiveAppearance];
	if(_pageReady)
		[self sendConfiguration];
}

// ==========
// = Bridge =
// ==========

- (void)webView:(WKWebView*)webView didFinishNavigation:(WKNavigation*)navigation
{
	[self sendConfiguration];
}

- (void)webView:(WKWebView*)webView decidePolicyForNavigationAction:(WKNavigationAction*)action decisionHandler:(void(^)(WKNavigationActionPolicy))decisionHandler
{
	if(action.request.URL.isFileURL && action.targetFrame.isMainFrame && [action.request.URL.lastPathComponent isEqualToString:@"terminal.html"])
		return decisionHandler(WKNavigationActionPolicyAllow);
	if(NSURL* url = action.request.URL; [url.scheme isEqualToString:@"http"] || [url.scheme isEqualToString:@"https"])
		[NSWorkspace.sharedWorkspace openURL:url];
	decisionHandler(WKNavigationActionPolicyCancel);
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView*)webView
{
	_pageReady = NO;
	[webView reload];
}

- (void)userContentController:(WKUserContentController*)controller didReceiveScriptMessage:(WKScriptMessage*)message
{
	NSDictionary* body = message.body;
	if(![body isKindOfClass:[NSDictionary class]])
		return;

	NSString* type = body[@"type"];
	if([type isEqualToString:@"ready"])
	{
		_pageReady = YES;
		_columns   = [body[@"cols"] unsignedShortValue];
		_rows      = [body[@"rows"] unsignedShortValue];
		if(!_pty && !_exited)
			[self launch];
		else if(_pty)
			[_pty resizeToColumns:_columns rows:_rows]; // the page was reloaded
		if(_wantsFocus)
		{
			_wantsFocus = NO;
			[self focus];
		}
	}
	else if([type isEqualToString:@"input"] && [body[@"data"] isKindOfClass:[NSString class]])
	{
		if(_exited)
		{
			if([body[@"data"] isEqualToString:@"\r"])
				[self restart];
			return;
		}
		[_pty writeData:[body[@"data"] dataUsingEncoding:NSUTF8StringEncoding]];
	}
	else if([type isEqualToString:@"binary"] && [body[@"data"] isKindOfClass:[NSString class]])
	{
		[_pty writeData:[body[@"data"] dataUsingEncoding:NSISOLatin1StringEncoding]];
	}
	else if([type isEqualToString:@"resize"])
	{
		_columns = [body[@"cols"] unsignedShortValue];
		_rows    = [body[@"rows"] unsignedShortValue];
		[_pty resizeToColumns:_columns rows:_rows];
	}
	else if([type isEqualToString:@"title"])
	{
		if(self.titleHandler && [body[@"title"] isKindOfClass:[NSString class]])
			self.titleHandler(body[@"title"]);
	}
	else if([type isEqualToString:@"attention"])
	{
		if(self.attentionHandler)
			self.attentionHandler([body[@"message"] isKindOfClass:[NSString class]] ? body[@"message"] : @"");
	}
	else if([type isEqualToString:@"focus"])
	{
		if(self.window.firstResponder != _webView)
			[self.window makeFirstResponder:_webView];
	}
}

// ===========
// = Process =
// ===========

- (void)launch
{
	BOOL isDirectory = NO;
	if(![NSFileManager.defaultManager fileExistsAtPath:_directory isDirectory:&isDirectory] || !isDirectory)
	{
		_exited = YES;
		return [self writeMessage:[NSString stringWithFormat:@"The project folder no longer exists: %@\r\nOpen the project again from its new location.", _directory.stringByAbbreviatingWithTildeInPath]];
	}
	_exited = NO;
	NSDictionary* environment = _environmentProvider ? _environmentProvider() : nil;
	_pty = [[AgentPty alloc] initWithCommand:_command directory:_directory environment:environment ?: @{ }];

	__weak AgentTerminalView* weakSelf = self;
	_pty.outputHandler = ^(NSData* data){
		[weakSelf appendOutput:data];
	};
	_pty.exitHandler = ^(int status){
		[weakSelf processDidExit:status];
	};

	NSError* error;
	if(![_pty launchWithColumns:_columns ?: 80 rows:_rows ?: 24 error:&error])
	{
		_pty = nil;
		_exited = YES;
		[self writeMessage:[NSString stringWithFormat:@"Could not start %@: %@\r\nPress Return to try again.", self.displayName ?: _command, error.localizedDescription]];
	}
	[self flushPendingPasteAfterDelay];
}

- (void)restart
{
	[_webView evaluateJavaScript:@"tmClear()" completionHandler:nil];
	[self launch];
}

- (void)processDidExit:(int)status
{
	_pty = nil;
	_exited = YES;
	NSString* reason = status == 0 ? @"exited" : [NSString stringWithFormat:@"exited with status %d", status];
	[self writeMessage:[NSString stringWithFormat:@"\r\n\x1b[2m[%@ %@ — press Return to start it again]\x1b[0m", self.displayName ?: _command, reason]];
	if(self.attentionHandler)
		self.attentionHandler(status == 0 ? @"Exited" : [NSString stringWithFormat:@"Exited with status %d", status]);
}

- (void)writeMessage:(NSString*)message
{
	[self appendOutput:[message dataUsingEncoding:NSUTF8StringEncoding]];
}

- (void)appendOutput:(NSData*)data
{
	if(!_pendingOutput)
	{
		_pendingOutput = [NSMutableData data];
		dispatch_async(dispatch_get_main_queue(), ^{
			[self flushOutput];
		});
	}
	[_pendingOutput appendData:data];
}

- (void)flushOutput
{
	NSData* data = _pendingOutput;
	_pendingOutput = nil;
	if(data.length)
		[_webView evaluateJavaScript:[NSString stringWithFormat:@"tmWrite('%@')", [data base64EncodedStringWithOptions:0]] completionHandler:nil];
}
@end
