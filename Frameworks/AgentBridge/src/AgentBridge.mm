#import "AgentBridge.h"
#import "AgentEditorContext.h"
#import "ClaudeIDEServer.h"
#import "AgentPaneController.h"
#import <DocumentWindow/DocumentWindowController.h>
#import <Preferences/Keys.h>

static void* kKVOContext = &kKVOContext;

@interface AgentBridgeWindow : NSObject
@property (nonatomic) AgentEditorContext* context;
@property (nonatomic) ClaudeIDEServer* claudeServer;
@property (nonatomic) AgentPaneController* pane;
@end

@implementation AgentBridgeWindow
@end

@interface AgentBridge () <NSMenuItemValidation>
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

	NSNotificationCenter* nc = NSNotificationCenter.defaultCenter;
	[nc addObserver:self selector:@selector(windowControllerDidOpen:) name:DocumentWindowControllerDidOpenNotification object:nil];
	[nc addObserver:self selector:@selector(windowControllerWillClose:) name:DocumentWindowControllerWillCloseNotification object:nil];
	[nc addObserver:self selector:@selector(applicationWillTerminate:) name:NSApplicationWillTerminateNotification object:NSApp];
	[NSUserDefaults.standardUserDefaults addObserver:self forKeyPath:kUserDefaultsClaudeIDEServerEnabledKey options:0 context:kKVOContext];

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

	// After the first group of window commands, before the window list.
	NSInteger index = 0;
	while(index < windowMenu.numberOfItems && !windowMenu.itemArray[index].isSeparatorItem)
		++index;
	[windowMenu insertItem:[NSMenuItem separatorItem] atIndex:index];
	[windowMenu insertItem:paneItem atIndex:index+1];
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
	AgentBridgeWindow* window = [_windows objectForKey:[self frontmostWindowController]];
	DocumentWindowController* controller = window.context.windowController;
	if(!controller)
		return;

	if(controller.sidePaneView && controller.sidePaneView == window.pane.view)
	{
		controller.sidePaneView = nil;
		return;
	}

	if(!window.pane)
	{
		window.pane = [[AgentPaneController alloc] initWithContext:window.context];
		__weak AgentBridgeWindow* weakWindow = window;
		window.pane.environmentProvider = ^NSDictionary*(NSString* agentIdentifier){
			uint16_t port = weakWindow.claudeServer.port;
			if([agentIdentifier isEqualToString:@"claude"] && port)
				return @{ @"CLAUDE_CODE_SSE_PORT": [NSString stringWithFormat:@"%u", port] };
			return @{ };
		};
		__weak DocumentWindowController* weakController = controller;
		window.pane.closeHandler = ^{
			weakController.sidePaneView = nil;
		};
	}
	controller.sidePaneView = window.pane.view;
	[window.pane focusAgent];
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
		[window.pane shutdown];
		[window.claudeServer stop];
		[window.context invalidate];
		[_windows removeObjectForKey:controller];
	}
}

- (void)applicationWillTerminate:(NSNotification*)aNotification
{
	for(AgentBridgeWindow* window in _windows.objectEnumerator.allObjects)
	{
		[window.pane shutdown];
		[window.claudeServer stop];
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
	[_windows setObject:window forKey:controller];
	[self updateTransportsForWindow:window];
}

- (void)updateTransportsForWindow:(AgentBridgeWindow*)window
{
	NSString* lockDirectory = [AgentBridge claudeLockDirectory];
	BOOL enabled = lockDirectory && [NSUserDefaults.standardUserDefaults boolForKey:kUserDefaultsClaudeIDEServerEnabledKey];
	if(enabled && !window.claudeServer)
	{
		window.claudeServer = [[ClaudeIDEServer alloc] initWithContext:window.context lockDirectory:lockDirectory];
		[window.claudeServer start];
	}
	else if(!enabled && window.claudeServer)
	{
		[window.claudeServer stop];
		window.claudeServer = nil;
	}
}
@end
