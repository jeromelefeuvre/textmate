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

@interface AgentPaneController ()
{
	AgentEditorContext* _context;
	NSPopUpButton* _agentPopUp;
	NSView* _body;
	NSView* _agentView;
	AgentChatViewController* _chat; // when _agentView is a chat
	AgentPaneAgent* _agent;
	NSSet<NSString*>* _installed;
	BOOL _wantsFocus;
}
@end

@implementation AgentPaneController
- (instancetype)initWithContext:(AgentEditorContext*)context
{
	if(self = [super initWithNibName:nil bundle:nil])
		_context = context;
	return self;
}

- (void)loadView
{
	_agentPopUp = [NSPopUpButton new];
	_agentPopUp.bordered    = NO;
	_agentPopUp.font        = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
	_agentPopUp.autoenablesItems = NO;
	_agentPopUp.toolTip     = @"Agent";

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
			[self startAgent:[self initialAgent]];
	});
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

- (AgentPaneAgent*)initialAgent
{
	NSString* saved = [NSUserDefaults.standardUserDefaults stringForKey:kUserDefaultsAgentPaneAgentKey];
	for(AgentPaneAgent* agent in [self allAgents])
	{
		if([agent.identifier isEqualToString:saved] && [self isAvailable:agent])
			return agent;
	}
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
	{
		if([self isAvailable:agent])
			return agent;
	}
	return nil;
}

- (void)rebuildMenu
{
	[_agentPopUp removeAllItems];
	NSMenu* menu = _agentPopUp.menu;

	[menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Your account"]];
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
	{
		BOOL available = [self isAvailable:agent];
		NSMenuItem* item = [menu addItemWithTitle:available || !_installed ? agent.title : [NSString stringWithFormat:@"%@ (not installed)", agent.title] action:NULL keyEquivalent:@""];
		item.representedObject = agent;
		item.enabled = available;
	}

	[menu addItem:[NSMenuItem sectionHeaderWithTitle:@"In TextMate"]];
	AgentPaneAgent* anthropic = AgentPaneAgent.anthropicAgent;
	NSMenuItem* anthropicItem = [menu addItemWithTitle:anthropic.title action:NULL keyEquivalent:@""];
	anthropicItem.representedObject = anthropic;
	anthropicItem.toolTip = @"Chat with Claude through the Anthropic API, billed to your API key";

	AgentPaneAgent* acp = AgentPaneAgent.acpAgent;
	NSMenuItem* acpItem = [menu addItemWithTitle:acp.command.length ? acp.title : @"ACP agent (set its command in Settings)" action:NULL keyEquivalent:@""];
	acpItem.representedObject = acp;
	acpItem.enabled = [self isAvailable:acp];
	acpItem.toolTip = acp.command;

	for(NSMenuItem* item in menu.itemArray)
	{
		if(item.representedObject)
		{
			item.target = self;
			item.action = @selector(takeAgentFrom:);
		}
	}

	NSInteger index = _agent ? [_agentPopUp indexOfItemWithRepresentedObject:_agent] : -1;
	if(index != -1)
		[_agentPopUp selectItemAtIndex:index];
}

- (void)takeAgentFrom:(NSMenuItem*)sender
{
	AgentPaneAgent* agent = sender.representedObject;
	if(agent == _agent)
		return;

	BOOL running = [_agentView isKindOfClass:[AgentTerminalView class]] ? [(AgentTerminalView*)_agentView isRunning] : _chat.isBusy;
	if(running)
	{
		NSAlert* alert = [NSAlert new];
		alert.messageText     = [NSString stringWithFormat:@"Stop %@ and start %@?", _agent.title, agent.title];
		alert.informativeText = @"The current session ends.";
		[alert addButtonWithTitle:@"Switch"];
		[alert addButtonWithTitle:@"Cancel"];
		[alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response){
			if(response == NSAlertFirstButtonReturn)
				[self startAgent:agent];
			else
				[self rebuildMenu];
		}];
		return;
	}
	[self startAgent:agent];
}

- (void)startAgent:(AgentPaneAgent*)agent
{
	[self stopAgent];
	_agent = agent;
	[self rebuildMenu];

	if(!agent)
		return [self showAgentView:[self placeholderView]];

	[NSUserDefaults.standardUserDefaults setObject:agent.identifier forKey:kUserDefaultsAgentPaneAgentKey];
	if(agent.kind == AgentPaneAgentKindTerminal)
	{
		NSDictionary* environment = self.environmentProvider ? self.environmentProvider(agent.identifier) : @{ };
		NSString* directory = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
		[self showAgentView:[[AgentTerminalView alloc] initWithCommand:agent.command directory:directory environment:environment ?: @{ }]];
	}
	else if(agent.kind == AgentPaneAgentKindAnthropic && !AgentKeychainAnthropicAPIKey() && !NSProcessInfo.processInfo.environment[@"ANTHROPIC_API_KEY"].length)
	{
		[self showAgentView:[self messageViewWithText:@"Add your Anthropic API key in Settings → Agents to chat with Claude here. Usage is billed to that key.\n\nTo use your Claude subscription instead, pick Claude Code above." buttonTitle:@"Open Settings" action:@selector(openSettings:)]];
	}
	else
	{
		id <AgentSession> session = agent.kind == AgentPaneAgentKindAnthropic ? [[AnthropicAgent alloc] initWithContext:_context] : [[AcpClient alloc] initWithCommand:agent.command context:_context];
		_chat = [[AgentChatViewController alloc] initWithSession:session context:_context];
		[self showAgentView:_chat.view];
	}
	if(_wantsFocus || self.view.window.firstResponder == self.view.window)
		[self focusAgent];
}

- (NSView*)placeholderView
{
	return [self messageViewWithText:@"No agent found. Install Claude Code (claude), Gemini CLI (gemini) or Codex (codex) and sign in once from a terminal, or pick Claude (API key) above." buttonTitle:nil action:NULL];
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
	if(_installed)
		[self rebuildMenu];
	if(_agent.kind == AgentPaneAgentKindAnthropic && !_chat)
		[self startAgent:_agent];
}

- (void)showAgentView:(NSView*)view
{
	[_agentView removeFromSuperview];
	_agentView = view;
	view.translatesAutoresizingMaskIntoConstraints = NO;
	[_body addSubview:view];
	[NSLayoutConstraint activateConstraints:@[
		[view.leadingAnchor constraintEqualToAnchor:_body.leadingAnchor],
		[view.trailingAnchor constraintEqualToAnchor:_body.trailingAnchor],
		[view.topAnchor constraintEqualToAnchor:_body.topAnchor],
		[view.bottomAnchor constraintEqualToAnchor:_body.bottomAnchor],
	]];
}

- (void)stopAgent
{
	if([_agentView isKindOfClass:[AgentTerminalView class]])
		[(AgentTerminalView*)_agentView terminate];
	[_chat shutdown];
	_chat = nil;
}

- (void)focusAgent
{
	_wantsFocus = YES;
	if([_agentView isKindOfClass:[AgentTerminalView class]])
	{
		_wantsFocus = NO;
		[(AgentTerminalView*)_agentView focus];
	}
	else if(_chat)
	{
		_wantsFocus = NO;
		[_chat focusInput];
	}
}

- (void)close:(id)sender
{
	if(self.closeHandler)
		self.closeHandler();
}

- (void)shutdown
{
	[self stopAgent];
	[_agentView removeFromSuperview];
	_agentView = nil;
	_agent     = nil;
}
@end
