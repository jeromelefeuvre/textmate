#import "AgentBridge.h"
#import "AgentEditorContext.h"
#import "ClaudeIDEServer.h"
#import "GeminiIDEServer.h"
#import "AgentPaneController.h"
#import <DocumentWindow/DocumentWindowController.h>
#import <Preferences/Keys.h>
#import <Preferences/AgentShell.h>

static void* kKVOContext = &kKVOContext;

@interface AgentBridgeWindow : NSObject
@property (nonatomic) AgentEditorContext* context;
@property (nonatomic) ClaudeIDEServer* claudeServer;
@property (nonatomic) GeminiIDEServer* geminiServer;
@property (nonatomic) AgentPaneController* pane;
@property (nonatomic) BOOL restoredPane; // the remembered pane state was applied
@property (nonatomic) NSButton* titlebarButton; // "Agents", right end of the title bar
@end

@implementation AgentBridgeWindow
@end

@interface AgentBridge () <NSMenuItemValidation, AgentEditorContextObserver>
{
	NSMapTable<DocumentWindowController*, AgentBridgeWindow*>* _windows;
}
@end

@implementation AgentBridge
+ (instancetype)sharedInstance
{
	static AgentBridge* sharedInstance = [self new];
	return sharedInstance;
}

+ (void)start
{
	[[self sharedInstance] start];
}

// Claude Code's configuration directory. Nil when Claude Code was never run
// here: TextMate does not create ~/.claude on its own.
+ (NSString*)claudeLockDirectory
{
	NSString* configDir = NSProcessInfo.processInfo.environment[@"CLAUDE_CONFIG_DIR"] ?: [NSHomeDirectory() stringByAppendingPathComponent:@".claude"];
	BOOL isDir = NO;
	if(![NSFileManager.defaultManager fileExistsAtPath:configDir isDirectory:&isDir] || !isDir)
		return nil;
	return [configDir stringByAppendingPathComponent:@"ide"];
}

- (void)start
{
	if(_windows)
		return;
	_windows = [NSMapTable strongToStrongObjectsMapTable];

	if(NSString* lockDirectory = [AgentBridge claudeLockDirectory])
		[ClaudeIDEServer removeStaleLockFilesInDirectory:lockDirectory];
	AgentWarmShellEnvironment(); // read the PATH before a chat agent needs it
	[GeminiIDEServer removeStaleDiscoveryFiles];

	NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
	[nc addObserver:self selector:@selector(windowControllerDidOpen:) name:DocumentWindowControllerDidOpenNotification object:nil];
	[nc addObserver:self selector:@selector(windowControllerWillClose:) name:DocumentWindowControllerWillCloseNotification object:nil];
	[nc addObserver:self selector:@selector(applicationWillTerminate:) name:NSApplicationWillTerminateNotification object:NSApp];
	[NSUserDefaults.standardUserDefaults addObserver:self forKeyPath:kUserDefaultsClaudeIDEServerEnabledKey options:0 context:kKVOContext];
	[NSUserDefaults.standardUserDefaults addObserver:self forKeyPath:kUserDefaultsGeminiIDEServerEnabledKey options:0 context:kKVOContext];

	for(DocumentWindowController* controller in DocumentWindowController.sortedControllers)
		[self attachToWindowController:controller];

	[self installMenuItem];
}

// ========
// = Menu =
// ========

- (void)installMenuItem
{
	NSMenu* windowMenu = NSApp.windowsMenu ?: [NSApp.mainMenu itemWithTitle:@"Window"].submenu;
	if(!windowMenu || [windowMenu indexOfItemWithTarget:self andAction:@selector(toggleAgentPane:)] != -1)
		return;

	NSMenuItem* paneItem = [[NSMenuItem alloc] initWithTitle:@"Show Agent Pane" action:@selector(toggleAgentPane:) keyEquivalent:@"a"];
	paneItem.keyEquivalentModifierMask = NSEventModifierFlagCommand|NSEventModifierFlagControl;
	paneItem.target = self;
	NSMenuItem* sendItem = [[NSMenuItem alloc] initWithTitle:@"Send Selection to Agent" action:@selector(sendSelectionToAgent:) keyEquivalent:@"k"];
	sendItem.keyEquivalentModifierMask = NSEventModifierFlagCommand|NSEventModifierFlagOption;
	sendItem.target = self;

	// After the first group of window commands, before the window list.
	NSInteger index = 0;
	while(index < windowMenu.numberOfItems && !windowMenu.itemArray[index].isSeparatorItem)
		++index;
	[windowMenu insertItem:[NSMenuItem separatorItem] atIndex:index];
	[windowMenu insertItem:paneItem atIndex:index+1];
	[windowMenu insertItem:sendItem atIndex:index+2];
}

- (DocumentWindowController*)frontmostWindowController
{
	for(NSWindow* window in NSApp.orderedWindows)
	{
		if([window.delegate isKindOfClass:[DocumentWindowController class]])
			return (DocumentWindowController*)window.delegate;
	}
	return nil;
}

- (BOOL)validateMenuItem:(NSMenuItem*)item
{
	if(item.action == @selector(sendSelectionToAgent:))
	{
		AgentBridgeWindow* window = [_windows objectForKey:[self frontmostWindowController]];
		BOOL hasSelection = !window.context.currentSelection.isEmpty;
		item.title = hasSelection ? @"Send Selection to Agent" : @"Send File to Agent";
		return window.context.currentSelection.path != nil;
	}
	if(item.action == @selector(toggleAgentPane:))
	{
		AgentBridgeWindow* window = [_windows objectForKey:[self frontmostWindowController]];
		BOOL visible = window.pane && window.context.windowController.sidePaneView == window.pane.view;
		item.title = visible ? @"Hide Agent Pane" : @"Show Agent Pane";
		return window != nil;
	}
	return YES;
}

// ==============
// = Agent pane =
// ==============

- (void)toggleAgentPane:(id)sender
{
	// The title bar button acts on its own window, which need not be in front.
	DocumentWindowController* controller = [self frontmostWindowController];
	if([sender isKindOfClass:[NSView class]] && [[sender window].delegate isKindOfClass:[DocumentWindowController class]])
		controller = (DocumentWindowController*)[sender window].delegate;
	AgentBridgeWindow* window = [_windows objectForKey:controller];
	if(!window)
		return;
	BOOL visible = window.pane && window.context.windowController.sidePaneView == window.pane.view;
	[self setAgentPaneVisible:!visible forWindow:window focus:YES];
}

// Like VS Code's "Insert At-Mention": shows the pane if needed and types a
// reference to the selection into the current tab's agent.
- (void)sendSelectionToAgent:(id)sender
{
	AgentBridgeWindow* window = [_windows objectForKey:[self frontmostWindowController]];
	AgentSelection* selection = window.context.currentSelection;
	if(!window || !selection.path)
		return NSBeep();
	if(!window.pane || window.context.windowController.sidePaneView != window.pane.view)
		[self setAgentPaneVisible:YES forWindow:window focus:NO];
	[window.pane sendSelection:selection];
}

- (void)setAgentPaneVisible:(BOOL)flag forWindow:(AgentBridgeWindow*)window focus:(BOOL)focus
{
	DocumentWindowController* controller = window.context.windowController;
	if(!controller)
		return;

	window.restoredPane = YES; // a choice made before restoring wins
	window.titlebarButton.state = flag ? NSControlStateValueOn : NSControlStateValueOff;
	if(!flag)
	{
		if(window.pane && controller.sidePaneView == window.pane.view)
			controller.sidePaneView = nil;
		return [self rememberPaneStateForWindow:window];
	}

	if(!window.pane)
	{
		AgentPaneController* pane = [[AgentPaneController alloc] initWithContext:window.context];
		NSDictionary* state = [self rememberedPaneStateForWindow:window];
		if([state[@"tabs"] isKindOfClass:[NSArray class]])
			pane.restoredTabAgentIdentifiers = state[@"tabs"];
		else if([state[@"agent"] isKindOfClass:[NSString class]])
			pane.restoredTabAgentIdentifiers = @[ state[@"agent"] ];
		pane.restoredSelectedTabIndex = [state[@"selected"] integerValue];
		if([state[@"tabStates"] isKindOfClass:[NSArray class]])
			pane.restoredTabStates = state[@"tabStates"];

		__weak AgentBridgeWindow* weakWindow = window;
		pane.environmentProvider = ^NSDictionary*(NSString* agentIdentifier){
			uint16_t port = weakWindow.claudeServer.port;
			if([agentIdentifier isEqualToString:@"claude"] && port)
				return @{ @"CLAUDE_CODE_SSE_PORT": [NSString stringWithFormat:@"%u", port] };
			if([agentIdentifier isEqualToString:@"gemini"])
				return weakWindow.geminiServer.environment ?: @{ };
			return @{ };
		};
		__weak AgentBridge* weakSelf = self;
		pane.closeHandler = ^{
			if(AgentBridgeWindow* strongWindow = weakWindow)
				[weakSelf setAgentPaneVisible:NO forWindow:strongWindow focus:NO];
		};
		pane.stateChangeHandler = ^{
			if(AgentBridgeWindow* strongWindow = weakWindow)
				[weakSelf rememberPaneStateForWindow:strongWindow];
		};
		window.pane = pane;
	}
	controller.sidePaneView = window.pane.view;
	if(focus)
		[window.pane focusAgent];
	[self rememberPaneStateForWindow:window];
}

// =========================
// = Remembered pane state =
// =========================

// Per project folder: whether the pane was visible and which agent it showed,
// so reopening a project brings its pane back.
static NSString* const kUserDefaultsAgentPaneStateKey = @"agentPaneState";
static NSUInteger const kRememberedProjects = 100;

- (NSDictionary*)rememberedPaneStateForWindow:(AgentBridgeWindow*)window
{
	NSString* folder = window.context.workspaceFolders.firstObject;
	NSDictionary* states = [NSUserDefaults.standardUserDefaults dictionaryForKey:kUserDefaultsAgentPaneStateKey];
	return folder && [states[folder] isKindOfClass:[NSDictionary class]] ? states[folder] : nil;
}

- (void)rememberPaneStateForWindow:(AgentBridgeWindow*)window
{
	NSString* folder = window.context.workspaceFolders.firstObject;
	if(!folder)
		return;

	BOOL visible = window.pane && window.context.windowController.sidePaneView == window.pane.view;
	NSDictionary* previous = [self rememberedPaneStateForWindow:window];
	NSMutableDictionary* state = [@{ @"visible": @(visible), @"used": NSDate.date } mutableCopy];
	if(window.pane.isViewLoaded && window.pane.tabAgentIdentifiers.count)
	{
		state[@"tabs"]      = window.pane.tabAgentIdentifiers;
		state[@"tabStates"] = window.pane.tabStates;
		state[@"selected"]  = @(window.pane.selectedTabIndex);
	}
	else if(previous[@"tabs"]) // pane hidden before its tabs were restored, or last tab closed
	{
		state[@"tabs"]      = previous[@"tabs"];
		state[@"tabStates"] = previous[@"tabStates"];
		state[@"selected"]  = previous[@"selected"] ?: @0;
	}

	NSMutableDictionary* states = [[NSUserDefaults.standardUserDefaults dictionaryForKey:kUserDefaultsAgentPaneStateKey] mutableCopy] ?: [NSMutableDictionary dictionary];
	states[folder] = state;

	if(states.count > kRememberedProjects)
	{
		NSArray* byAge = [states keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary* lhs, NSDictionary* rhs){
			return [lhs[@"used"] compare:rhs[@"used"] ?: NSDate.distantPast];
		}];
		[states removeObjectsForKeys:[byAge subarrayWithRange:NSMakeRange(0, states.count - kRememberedProjects)]];
	}
	[NSUserDefaults.standardUserDefaults setObject:states forKey:kUserDefaultsAgentPaneStateKey];
}

- (void)restorePaneForWindow:(AgentBridgeWindow*)window
{
	if(window.restoredPane || !window.context.workspaceFolders.count)
		return;
	window.restoredPane = YES;
	if([[self rememberedPaneStateForWindow:window][@"visible"] boolValue])
		[self setAgentPaneVisible:YES forWindow:window focus:NO];
}

- (void)editorContextDidChangeWorkspaceFolders:(AgentEditorContext*)context
{
	for(AgentBridgeWindow* window in _windows.objectEnumerator)
	{
		if(window.context == context)
			[self restorePaneForWindow:window];
	}
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(id)object change:(NSDictionary*)change context:(void*)context
{
	if(context != kKVOContext)
		return [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
	for(DocumentWindowController* controller in _windows.keyEnumerator.allObjects)
		[self updateTransportsForWindow:[_windows objectForKey:controller]];
}

- (void)windowControllerDidOpen:(NSNotification*)aNotification
{
	[self attachToWindowController:aNotification.object];
}

- (void)windowControllerWillClose:(NSNotification*)aNotification
{
	DocumentWindowController* controller = aNotification.object;
	if(AgentBridgeWindow* window = [_windows objectForKey:controller])
	{
		[self rememberPaneStateForWindow:window]; // tab names and sessions as they are now
		[window.pane shutdown];
		[window.claudeServer stop];
		[window.geminiServer stop];
		[window.context invalidate];
		[_windows removeObjectForKey:controller];
	}
}

- (void)applicationWillTerminate:(NSNotification*)aNotification
{
	for(AgentBridgeWindow* window in _windows.objectEnumerator.allObjects)
	{
		[self rememberPaneStateForWindow:window];
		[window.pane shutdown];
		[window.claudeServer stop];
		[window.geminiServer stop];
		[window.context invalidate];
	}
	[_windows removeAllObjects];
}

- (void)attachToWindowController:(DocumentWindowController*)controller
{
	if(!controller || [_windows objectForKey:controller])
		return;

	AgentBridgeWindow* window = [AgentBridgeWindow new];
	window.context = [[AgentEditorContext alloc] initWithWindowController:controller];
	[window.context addObserver:self];
	[_windows setObject:window forKey:controller];
	[self updateTransportsForWindow:window];
	[self addTitlebarButtonForWindow:window];

	// After the window has been laid out, so the pane gets its width.
	__weak AgentBridgeWindow* weakWindow = window;
	dispatch_async(dispatch_get_main_queue(), ^{
		if(AgentBridgeWindow* strongWindow = weakWindow)
			[self restorePaneForWindow:strongWindow];
	});
}

// An "Agents" button at the right end of the title bar, pressed while the
// pane is shown.
- (void)addTitlebarButtonForWindow:(AgentBridgeWindow*)window
{
	NSWindow* nsWindow = window.context.windowController.window;
	if(!nsWindow)
		return;

	NSImage* image = [NSImage imageWithSystemSymbolName:@"sparkles" accessibilityDescription:nil];
	NSButton* button = [NSButton buttonWithTitle:@"Agents" image:image target:self action:@selector(toggleAgentPane:)];
	button.buttonType    = NSButtonTypePushOnPushOff;
	button.bezelStyle    = NSBezelStyleToolbar;
	button.controlSize   = NSControlSizeSmall;
	button.font          = [NSFont systemFontOfSize:[NSFont systemFontSizeForControlSize:NSControlSizeSmall]];
	button.imagePosition = NSImageLeading;
	button.toolTip       = @"Show or hide the Agents pane (⌃⌘A)";
	button.translatesAutoresizingMaskIntoConstraints = NO;

	NSView* container = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(button.frame) + 12, 28)];
	[container addSubview:button];
	[NSLayoutConstraint activateConstraints:@[
		[button.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
		[button.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-8],
		[button.centerYAnchor constraintEqualToAnchor:container.centerYAnchor],
	]];

	NSTitlebarAccessoryViewController* accessory = [[NSTitlebarAccessoryViewController alloc] init];
	accessory.view            = container;
	accessory.layoutAttribute = NSLayoutAttributeTrailing;
	[nsWindow addTitlebarAccessoryViewController:accessory];
	window.titlebarButton = button;
}

// The diff opens right away; the pane marks the agent's tab if it is in
// the background.
- (void(^)(void))diffHandlerForAgent:(NSString*)agentIdentifier window:(AgentBridgeWindow*)window
{
	__weak AgentBridgeWindow* weakWindow = window;
	return ^{
		[weakWindow.pane agent:agentIdentifier needsAttention:@"Proposed an edit"];
	};
}

- (void)updateTransportsForWindow:(AgentBridgeWindow*)window
{
	NSString* lockDirectory = [AgentBridge claudeLockDirectory];
	BOOL enabled = lockDirectory && [NSUserDefaults.standardUserDefaults boolForKey:kUserDefaultsClaudeIDEServerEnabledKey];
	if(enabled && !window.claudeServer)
	{
		window.claudeServer = [[ClaudeIDEServer alloc] initWithContext:window.context lockDirectory:lockDirectory];
		window.claudeServer.diffHandler = [self diffHandlerForAgent:@"claude" window:window];
		[window.claudeServer start];
	}
	else if(!enabled && window.claudeServer)
	{
		[window.claudeServer stop];
		window.claudeServer = nil;
	}

	BOOL geminiEnabled = [NSUserDefaults.standardUserDefaults boolForKey:kUserDefaultsGeminiIDEServerEnabledKey];
	if(geminiEnabled && !window.geminiServer)
	{
		window.geminiServer = [[GeminiIDEServer alloc] initWithContext:window.context];
		window.geminiServer.diffHandler = [self diffHandlerForAgent:@"gemini" window:window];
		[window.geminiServer start];
	}
	else if(!geminiEnabled && window.geminiServer)
	{
		[window.geminiServer stop];
		window.geminiServer = nil;
	}
}
@end
