#import "AgentPaneController.h"
#import "AgentEditorContext.h"
#import "AgentTerminalView.h"
#import "AgentChatViewController.h"
#import "AnthropicAgent.h"
#import "AcpClient.h"
#import <Preferences/Keys.h>
#import <Preferences/AgentKeychain.h>

static NSString* const kUserDefaultsAgentPaneAgentKey = @"agentPaneAgent";

// ==========
// = Agents =
// ==========

typedef NS_ENUM(NSInteger, AgentPaneAgentKind) {
	AgentPaneAgentKindTerminal,  // a CLI agent in the embedded terminal
	AgentPaneAgentKindAnthropic, // the chat view over AnthropicAgent
	AgentPaneAgentKindACP,       // the chat view over AcpClient
};

@interface AgentPaneAgent : NSObject
@property (nonatomic) AgentPaneAgentKind kind;
@property (nonatomic) NSString* identifier;
@property (nonatomic) NSString* title;
@property (nonatomic) NSString* command;
@end

@implementation AgentPaneAgent
+ (instancetype)agentWithIdentifier:(NSString*)identifier title:(NSString*)title command:(NSString*)command
{
	AgentPaneAgent* agent = [self new];
	agent.identifier = identifier;
	agent.title      = title;
	agent.command    = command;
	return agent;
}

+ (NSArray<AgentPaneAgent*>*)terminalAgents
{
	static NSArray* agents = @[
		[self agentWithIdentifier:@"claude" title:@"Claude Code" command:@"claude"],
		[self agentWithIdentifier:@"gemini" title:@"Gemini CLI"  command:@"gemini"],
		[self agentWithIdentifier:@"codex"  title:@"Codex"       command:@"codex"],
	];
	return agents;
}

+ (instancetype)anthropicAgent
{
	static AgentPaneAgent* agent = [self agentWithIdentifier:@"anthropic-api" title:@"Claude (API key)" command:nil];
	agent.kind = AgentPaneAgentKindAnthropic;
	return agent;
}

// The ACP command comes from Settings, so its entry is rebuilt each time.
+ (instancetype)acpAgent
{
	static AgentPaneAgent* agent = [self agentWithIdentifier:@"acp" title:@"ACP agent" command:nil];
	agent.kind    = AgentPaneAgentKindACP;
	agent.command = [[NSUserDefaults.standardUserDefaults stringForKey:kUserDefaultsAgentCommandKey] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	agent.title   = agent.command.length ? [NSString stringWithFormat:@"ACP: %@", [agent.command componentsSeparatedByString:@" "].firstObject.lastPathComponent] : @"ACP agent";
	return agent;
}
@end

// Which agent commands the user's login shell can find, looked up once.
static void FindInstalledAgents (void(^completion)(NSSet<NSString*>* commands))
{
	static NSSet* found;
	static NSMutableArray* waiting;
	if(found)
		return completion(found);
	if(waiting)
		return (void)[waiting addObject:completion];
	waiting = [NSMutableArray arrayWithObject:completion];

	NSMutableArray* names = [NSMutableArray array];
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
		[names addObject:agent.command];

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSString* shell = NSProcessInfo.processInfo.environment[@"SHELL"] ?: @"/bin/zsh";
		NSTask* task = [NSTask new];
		task.executableURL  = [NSURL fileURLWithPath:shell];
		task.arguments      = @[ @"-l", @"-c", [NSString stringWithFormat:@"for c in %@; do command -v \"$c\" >/dev/null 2>&1 && echo \"$c\"; done", [names componentsJoinedByString:@" "]] ];
		task.standardOutput = [NSPipe pipe];
		task.standardError  = NSFileHandle.fileHandleWithNullDevice;
		task.standardInput  = NSFileHandle.fileHandleWithNullDevice;

		NSMutableSet* result = [NSMutableSet set];
		if([task launchAndReturnError:nil])
		{
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
				if(task.isRunning)
					[task terminate];
			});
			NSData* data = [[task.standardOutput fileHandleForReading] readDataToEndOfFile];
			[task waitUntilExit];
			for(NSString* line in [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
			{
				if(line.length)
					[result addObject:line];
			}
		}

		dispatch_async(dispatch_get_main_queue(), ^{
			found = result;
			NSArray* blocks = waiting;
			waiting = nil;
			for(void(^block)(NSSet*) in blocks)
				block(found);
		});
	});
}

// ========
// = Pane =
// ========

// One running agent and the view showing it. A pane keeps one per agent, so
// switching agents in the picker leaves the others running.
@interface AgentPaneSession : NSObject
@property (nonatomic) NSString* command;          // what was started; an ACP session is replaced when Settings change it
@property (nonatomic) NSView* view;
@property (nonatomic) AgentTerminalView* terminal; // terminal agents
@property (nonatomic) AgentChatViewController* chat; // chat agents
@end

@implementation AgentPaneSession
- (BOOL)isLive
{
	return _terminal ? _terminal.isRunning : _chat != nil;
}

- (void)stop
{
	[_terminal terminate];
	[_chat shutdown];
	[_view removeFromSuperview];
}
@end

@interface AgentPaneController ()
{
	AgentEditorContext* _context;
	NSPopUpButton* _agentPopUp;
	NSView* _body;
	NSView* _shownView;
	AgentPaneAgent* _agent;
	NSMutableDictionary<NSString*, AgentPaneSession*>* _sessions; // agent identifier -> session
	NSSet<NSString*>* _installed;
	BOOL _wantsFocus;
}
@end

@implementation AgentPaneController
- (instancetype)initWithContext:(AgentEditorContext*)context
{
	if(self = [super initWithNibName:nil bundle:nil])
	{
		_context  = context;
		_sessions = [NSMutableDictionary dictionary];
	}
	return self;
}

- (void)loadView
{
	_agentPopUp = [NSPopUpButton new];
	_agentPopUp.bordered         = NO;
	_agentPopUp.font             = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
	_agentPopUp.autoenablesItems = NO;
	_agentPopUp.toolTip          = @"Agent";

	NSButton* closeButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Close agent pane"] target:self action:@selector(close:)];
	closeButton.bordered = NO;
	closeButton.toolTip  = @"Hide the agent pane (⌃⌘A)";

	NSStackView* header = [NSStackView stackViewWithViews:@[ _agentPopUp, closeButton ]];
	header.edgeInsets = NSEdgeInsetsMake(4, 6, 4, 8);
	[_agentPopUp setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSBox* separator = [NSBox new];
	separator.boxType = NSBoxSeparator;

	_body = [NSView new];

	NSStackView* stack = [NSStackView stackViewWithViews:@[ header, separator, _body ]];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.spacing     = 0;
	for(NSView* view in @[ header, separator, _body ])
		[view.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
	[_body setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];
	[_body setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];

	self.view = stack;
	[self rebuildMenu];

	FindInstalledAgents(^(NSSet<NSString*>* installed){
		_installed = installed;
		[self rebuildMenu];
		if(!_agent)
			[self selectAgent:[self initialAgent]];
	});
}

- (NSString*)agentIdentifier
{
	return _agent.identifier;
}

- (NSArray<AgentPaneAgent*>*)allAgents
{
	return [AgentPaneAgent.terminalAgents arrayByAddingObjectsFromArray:@[ AgentPaneAgent.anthropicAgent, AgentPaneAgent.acpAgent ]];
}

- (BOOL)isAvailable:(AgentPaneAgent*)agent
{
	switch(agent.kind)
	{
		case AgentPaneAgentKindTerminal:  return [_installed containsObject:agent.command];
		case AgentPaneAgentKindAnthropic: return YES; // asks for a key when there is none
		case AgentPaneAgentKindACP:       return agent.command.length != 0;
	}
	return NO;
}

// The window's remembered agent, then the last one used anywhere, then the
// first installed command-line agent.
- (AgentPaneAgent*)initialAgent
{
	NSArray* candidates = @[ self.preferredAgentIdentifier ?: @"", [NSUserDefaults.standardUserDefaults stringForKey:kUserDefaultsAgentPaneAgentKey] ?: @"" ];
	for(NSString* identifier in candidates)
	{
		for(AgentPaneAgent* agent in [self allAgents])
		{
			if([agent.identifier isEqualToString:identifier] && [self isAvailable:agent])
				return agent;
		}
	}
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
	{
		if([self isAvailable:agent])
			return agent;
	}
	return nil;
}

// ========
// = Menu =
// ========

- (NSMenuItem*)addItemForAgent:(AgentPaneAgent*)agent title:(NSString*)title enabled:(BOOL)enabled toMenu:(NSMenu*)menu
{
	NSMenuItem* item = [menu addItemWithTitle:title action:@selector(takeAgentFrom:) keyEquivalent:@""];
	item.target            = self;
	item.representedObject = agent;
	item.enabled           = enabled;
	if(_sessions[agent.identifier].isLive)
	{
		NSImage* dot = [NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:@"Running"];
		item.image = [dot imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:6 weight:NSFontWeightRegular]];
		item.toolTip = @"Running";
	}
	return item;
}

- (void)rebuildMenu
{
	[_agentPopUp removeAllItems];
	NSMenu* menu = _agentPopUp.menu;

	[menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Your account"]];
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
	{
		BOOL available = [self isAvailable:agent];
		[self addItemForAgent:agent title:available || !_installed ? agent.title : [NSString stringWithFormat:@"%@ (not installed)", agent.title] enabled:available toMenu:menu];
	}

	[menu addItem:[NSMenuItem sectionHeaderWithTitle:@"In TextMate"]];
	AgentPaneAgent* anthropic = AgentPaneAgent.anthropicAgent;
	[self addItemForAgent:anthropic title:anthropic.title enabled:YES toMenu:menu].toolTip = @"Chat with Claude through the Anthropic API, billed to your API key";
	AgentPaneAgent* acp = AgentPaneAgent.acpAgent;
	[self addItemForAgent:acp title:acp.command.length ? acp.title : @"ACP agent (set its command in Settings)" enabled:[self isAvailable:acp] toMenu:menu];

	if(_agent && _sessions[_agent.identifier].isLive)
	{
		[menu addItem:[NSMenuItem separatorItem]];
		NSMenuItem* endItem = [menu addItemWithTitle:[NSString stringWithFormat:@"End %@ Session", _agent.title] action:@selector(endCurrentSession:) keyEquivalent:@""];
		endItem.target = self;
	}

	NSInteger index = _agent ? [_agentPopUp indexOfItemWithRepresentedObject:_agent] : -1;
	if(index != -1)
		[_agentPopUp selectItemAtIndex:index];
}

- (void)takeAgentFrom:(NSMenuItem*)sender
{
	[self selectAgent:sender.representedObject];
}

- (void)endCurrentSession:(id)sender
{
	AgentPaneAgent* agent = _agent;
	AgentPaneSession* session = _sessions[agent.identifier];
	if(!session)
		return;

	BOOL busy = session.terminal ? session.terminal.isRunning : session.chat.isBusy;
	void(^end)(void) = ^{
		[session stop];
		[_sessions removeObjectForKey:agent.identifier];
		_shownView = nil;
		_agent     = nil;
		[self selectAgent:agent]; // a fresh session
	};
	if(!busy && !session.chat)
		return end();

	NSAlert* alert = [NSAlert new];
	alert.messageText     = [NSString stringWithFormat:@"End the %@ session?", agent.title];
	alert.informativeText = session.chat ? @"The conversation is cleared and a new session starts." : @"The agent is stopped and a new session starts.";
	[alert addButtonWithTitle:@"End Session"];
	[alert addButtonWithTitle:@"Cancel"];
	[alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response){
		if(response == NSAlertFirstButtonReturn)
			end();
		else
			[self rebuildMenu];
	}];
}

// ============
// = Sessions =
// ============

- (void)selectAgent:(AgentPaneAgent*)agent
{
	if(agent == _agent && _shownView)
		return [self rebuildMenu];

	_agent = agent;
	if(!agent)
	{
		[self rebuildMenu];
		return [self show:[self placeholderView]];
	}
	[NSUserDefaults.standardUserDefaults setObject:agent.identifier forKey:kUserDefaultsAgentPaneAgentKey];

	AgentPaneSession* session = _sessions[agent.identifier];
	if(session && session.command && ![session.command isEqualToString:agent.command ?: @""])
	{
		[session stop]; // the ACP command changed in Settings
		[_sessions removeObjectForKey:agent.identifier];
		session = nil;
	}
	if(!session)
		session = [self startSessionForAgent:agent];

	[self show:session ? session.view : [self missingKeyView]];
	[self rebuildMenu];
	if(self.agentChangeHandler)
		self.agentChangeHandler(agent.identifier);
	if(_wantsFocus || self.view.window.firstResponder == self.view.window || [self focusIsInPane])
		[self focusAgent];
}

// Nil when the agent cannot start yet (Claude through the API without a key).
- (AgentPaneSession*)startSessionForAgent:(AgentPaneAgent*)agent
{
	AgentPaneSession* session = [AgentPaneSession new];
	session.command = agent.command ?: @"";

	if(agent.kind == AgentPaneAgentKindTerminal)
	{
		NSDictionary* environment = self.environmentProvider ? self.environmentProvider(agent.identifier) : @{ };
		NSString* directory = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
		session.terminal = [[AgentTerminalView alloc] initWithCommand:agent.command directory:directory environment:environment ?: @{ }];
		session.view     = session.terminal;
	}
	else
	{
		if(agent.kind == AgentPaneAgentKindAnthropic && !AgentKeychainAnthropicAPIKey() && !NSProcessInfo.processInfo.environment[@"ANTHROPIC_API_KEY"].length)
			return nil;
		id <AgentSession> agentSession = agent.kind == AgentPaneAgentKindAnthropic ? [[AnthropicAgent alloc] initWithContext:_context] : [[AcpClient alloc] initWithCommand:agent.command context:_context];
		session.chat = [[AgentChatViewController alloc] initWithSession:agentSession context:_context];
		session.view = session.chat.view;
	}
	_sessions[agent.identifier] = session;
	return session;
}

- (BOOL)focusIsInPane
{
	NSResponder* responder = self.view.window.firstResponder;
	return [responder isKindOfClass:[NSView class]] && [(NSView*)responder isDescendantOf:self.view];
}

// Every session view stays in the pane; only the current one is visible.
// Removing a WKWebView from its window lets WebKit suspend it, which would
// stall a terminal agent working in the background.
- (void)show:(NSView*)view
{
	if(_shownView == view && !view.hidden)
		return;
	BOOL hadFocus = [self focusIsInPane];

	if(view && view.superview != _body)
	{
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[_body addSubview:view];
		[NSLayoutConstraint activateConstraints:@[
			[view.leadingAnchor constraintEqualToAnchor:_body.leadingAnchor],
			[view.trailingAnchor constraintEqualToAnchor:_body.trailingAnchor],
			[view.topAnchor constraintEqualToAnchor:_body.topAnchor],
			[view.bottomAnchor constraintEqualToAnchor:_body.bottomAnchor],
		]];
	}

	NSMutableSet* sessionViews = [NSMutableSet set];
	for(AgentPaneSession* session in _sessions.allValues)
		[sessionViews addObject:session.view];
	for(NSView* subview in [_body.subviews copy])
	{
		if(subview == view)
			subview.hidden = NO;
		else if([sessionViews containsObject:subview])
			subview.hidden = YES;
		else
			[subview removeFromSuperview]; // placeholder and message views
	}

	_shownView = view;
	if(hadFocus)
		_wantsFocus = YES;
}

- (NSView*)placeholderView
{
	return [self messageViewWithText:@"No agent found. Install Claude Code (claude), Gemini CLI (gemini) or Codex (codex) and sign in once from a terminal, or pick Claude (API key) above." buttonTitle:nil action:NULL];
}

- (NSView*)missingKeyView
{
	return [self messageViewWithText:@"Add your Anthropic API key in Settings → Agents to chat with Claude here. Usage is billed to that key.\n\nTo use your Claude subscription instead, pick Claude Code above." buttonTitle:@"Open Settings" action:@selector(openSettings:)];
}

- (NSView*)messageViewWithText:(NSString*)text buttonTitle:(NSString*)buttonTitle action:(SEL)action
{
	NSTextField* label = [NSTextField wrappingLabelWithString:text];
	label.alignment = NSTextAlignmentCenter;
	label.textColor = NSColor.secondaryLabelColor;

	NSMutableArray* views = [NSMutableArray arrayWithObject:label];
	if(buttonTitle)
		[views addObject:[NSButton buttonWithTitle:buttonTitle target:self action:action]];

	NSStackView* stack = [NSStackView stackViewWithViews:views];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.spacing     = 12;
	stack.translatesAutoresizingMaskIntoConstraints = NO;

	NSView* view = [NSView new];
	[view addSubview:stack];
	[NSLayoutConstraint activateConstraints:@[
		[stack.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
		[stack.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:24],
		[stack.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-24],
		[label.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
	]];
	return view;
}

- (void)openSettings:(id)sender
{
	[NSApp sendAction:NSSelectorFromString(@"showPreferences:") to:nil from:self];
}

// The API key or ACP command may have changed in Settings meanwhile.
- (void)viewDidAppear
{
	[super viewDidAppear];
	if(!_installed)
		return;
	AgentPaneAgent* agent = _agent;
	if(agent && (!_sessions[agent.identifier] || agent.kind == AgentPaneAgentKindACP))
	{
		_shownView = nil;
		_agent     = nil;
		[self selectAgent:agent];
	}
	else
	{
		[self rebuildMenu];
	}
}

- (void)focusAgent
{
	_wantsFocus = YES;
	AgentPaneSession* session = _sessions[_agent.identifier];
	if(session.terminal)
	{
		_wantsFocus = NO;
		[session.terminal focus];
	}
	else if(session.chat)
	{
		_wantsFocus = NO;
		[session.chat focusInput];
	}
}

- (void)close:(id)sender
{
	if(self.closeHandler)
		self.closeHandler();
}

- (void)shutdown
{
	for(AgentPaneSession* session in _sessions.allValues)
		[session stop];
	[_sessions removeAllObjects];
	[_shownView removeFromSuperview];
	_shownView = nil;
	_agent     = nil;
}
@end
