#import "AgentPaneController.h"
#import "AgentEditorContext.h"
#import "AgentTerminalView.h"

static NSString* const kUserDefaultsAgentPaneAgentKey = @"agentPaneAgent";

// ==========
// = Agents =
// ==========

@interface AgentPaneAgent : NSObject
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
	_agentPopUp.target      = self;
	_agentPopUp.action      = @selector(takeAgentFrom:);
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

- (AgentPaneAgent*)initialAgent
{
	NSString* saved = [NSUserDefaults.standardUserDefaults stringForKey:kUserDefaultsAgentPaneAgentKey];
	AgentPaneAgent* fallback = nil;
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
	{
		if([agent.identifier isEqualToString:saved] && [_installed containsObject:agent.command])
			return agent;
		if(!fallback && [_installed containsObject:agent.command])
			fallback = agent;
	}
	return fallback;
}

- (void)rebuildMenu
{
	[_agentPopUp removeAllItems];
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
	{
		BOOL installed = [_installed containsObject:agent.command];
		[_agentPopUp addItemWithTitle:installed || !_installed ? agent.title : [NSString stringWithFormat:@"%@ (not installed)", agent.title]];
		_agentPopUp.lastItem.representedObject = agent;
		_agentPopUp.lastItem.enabled = installed;
	}
	if(_agent)
		[_agentPopUp selectItemAtIndex:[_agentPopUp indexOfItemWithRepresentedObject:_agent]];
}

- (void)takeAgentFrom:(NSPopUpButton*)sender
{
	AgentPaneAgent* agent = sender.selectedItem.representedObject;
	if(agent == _agent)
		return;

	if([_agentView isKindOfClass:[AgentTerminalView class]] && [(AgentTerminalView*)_agentView isRunning])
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
	NSDictionary* environment = self.environmentProvider ? self.environmentProvider(agent.identifier) : @{ };
	NSString* directory = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
	[self showAgentView:[[AgentTerminalView alloc] initWithCommand:agent.command directory:directory environment:environment ?: @{ }]];
	if(_wantsFocus || self.view.window.firstResponder == self.view.window)
		[self focusAgent];
}

- (NSView*)placeholderView
{
	NSTextField* label = [NSTextField wrappingLabelWithString:@"No agent found. Install Claude Code (claude), Gemini CLI (gemini) or Codex (codex), sign in once from a terminal, then reopen this pane."];
	label.alignment = NSTextAlignmentCenter;
	label.textColor = NSColor.secondaryLabelColor;
	NSView* view = [NSView new];
	label.translatesAutoresizingMaskIntoConstraints = NO;
	[view addSubview:label];
	[NSLayoutConstraint activateConstraints:@[
		[label.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
		[label.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:24],
		[label.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-24],
	]];
	return view;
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
}

- (void)focusAgent
{
	_wantsFocus = YES;
	if([_agentView isKindOfClass:[AgentTerminalView class]])
	{
		_wantsFocus = NO;
		[(AgentTerminalView*)_agentView focus];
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
