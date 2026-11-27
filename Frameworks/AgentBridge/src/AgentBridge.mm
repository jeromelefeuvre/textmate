#import "AgentBridge.h"
#import "AgentEditorContext.h"
#import "ClaudeIDEServer.h"
#import <DocumentWindow/DocumentWindowController.h>
#import <Preferences/Keys.h>

static void* kKVOContext = &kKVOContext;

@interface AgentBridgeWindow : NSObject
@property (nonatomic) AgentEditorContext* context;
@property (nonatomic) ClaudeIDEServer* claudeServer;
@end

@implementation AgentBridgeWindow
@end

@interface AgentBridge ()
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
		[window.claudeServer stop];
		[window.context invalidate];
		[_windows removeObjectForKey:controller];
	}
}

- (void)applicationWillTerminate:(NSNotification*)aNotification
{
	for(AgentBridgeWindow* window in _windows.objectEnumerator.allObjects)
	{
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
