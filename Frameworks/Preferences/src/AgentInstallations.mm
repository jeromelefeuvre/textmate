#import "AgentInstallations.h"
#import "AgentShell.h"

NSString* const AgentInstallationsDidChangeNotification = @"AgentInstallationsDidChangeNotification";

static NSTimeInterval const kCheckTimeout   = 30;
static NSTimeInterval const kInstallTimeout = 600;

@interface AgentInstallation ()
@property (nonatomic, readwrite) NSString* identifier;
@property (nonatomic, readwrite) NSString* title;
@property (nonatomic, readwrite) NSString* command;
@property (nonatomic, readwrite) NSString* installCommand;
@property (nonatomic, readwrite) BOOL requiresNode;
@property (nonatomic, readwrite, getter = isInstalled) BOOL installed;
@property (nonatomic, readwrite) NSString* path;
@property (nonatomic, readwrite) NSString* version;
@end

@implementation AgentInstallation
+ (instancetype)agentWithIdentifier:(NSString*)identifier title:(NSString*)title command:(NSString*)command installCommand:(NSString*)installCommand requiresNode:(BOOL)requiresNode
{
	AgentInstallation* agent = [self new];
	agent.identifier     = identifier;
	agent.title          = title;
	agent.command        = command;
	agent.installCommand = installCommand;
	agent.requiresNode   = requiresNode;
	return agent;
}
@end

// Runs script with the user's login shell and the PATH of an interactive
// one, so commands are found as in their terminal.
static void RunInLoginShell (NSString* script, NSTimeInterval timeout, void(^completion)(int status, NSString* output))
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSString* shell = AgentShellPath();
		NSPipe* pipe = [NSPipe pipe];
		NSTask* task = [NSTask new];
		// The script runs in a process group of its own, so the timeout can
		// stop what it started (curl, npm), which holds the pipe open.
		task.executableURL  = [NSURL fileURLWithPath:@"/bin/sh"];
		task.arguments      = @[ @"-c", @"set -m; \"$0\" -l -c \"$1\" & wait $!", shell, script ];
		task.currentDirectoryURL = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
		task.standardOutput = pipe;
		task.standardError  = pipe;
		task.standardInput  = NSFileHandle.fileHandleWithNullDevice;

		NSMutableDictionary* environment = [AgentShellEnvironment() mutableCopy];
		environment[@"CI"]          = @"1"; // installers stay non-interactive
		environment[@"NO_COLOR"]    = @"1";
		environment[@"NPM_CONFIG_FUND"]  = @"false";
		environment[@"NPM_CONFIG_AUDIT"] = @"false";
		task.environment = environment;

		NSError* error;
		if(![task launchAndReturnError:&error])
		{
			dispatch_async(dispatch_get_main_queue(), ^{ completion(-1, error.localizedDescription); });
			return;
		}
		__block BOOL timedOut = NO;
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
			if(!task.isRunning)
				return;
			timedOut = YES;
			// sh's job control put the login shell in a group led by itself:
			// the group id is that shell's pid, found as sh's only child.
			pid_t shellPid = 0;
			NSTask* pgrep = [NSTask new];
			NSPipe* pgrepOut = [NSPipe pipe];
			pgrep.executableURL  = [NSURL fileURLWithPath:@"/usr/bin/pgrep"];
			pgrep.arguments      = @[ @"-P", [NSString stringWithFormat:@"%d", task.processIdentifier] ];
			pgrep.standardOutput = pgrepOut;
			if([pgrep launchAndReturnError:nil])
			{
				NSData* pids = [pgrepOut.fileHandleForReading readDataToEndOfFile];
				[pgrep waitUntilExit];
				shellPid = [[[NSString alloc] initWithData:pids encoding:NSUTF8StringEncoding] intValue];
			}
			if(shellPid > 0)
				kill(-shellPid, SIGKILL);
			[task terminate];
		});

		NSData* data = [[pipe fileHandleForReading] readDataToEndOfFile];
		[task waitUntilExit];
		NSString* output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
		int status = timedOut ? -1 : task.terminationStatus;
		if(timedOut)
			output = [output stringByAppendingFormat:@"\nStopped after %.0f seconds.", timeout];
		dispatch_async(dispatch_get_main_queue(), ^{ completion(status, output); });
	});
}

static NSArray<AgentInstallation*>* gAgents;
static BOOL gHasChecked;
static BOOL gNodeInstalled;
static BOOL gChecking;
static NSMutableArray* gWaiting;

@implementation AgentInstallations
+ (NSArray<AgentInstallation*>*)agents
{
	if(!gAgents)
	{
		gAgents = @[
			[AgentInstallation agentWithIdentifier:@"claude" title:@"Claude Code" command:@"claude" installCommand:@"set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash" requiresNode:NO],
			[AgentInstallation agentWithIdentifier:@"gemini" title:@"Gemini CLI"  command:@"gemini" installCommand:@"npm install -g @google/gemini-cli" requiresNode:YES],
			[AgentInstallation agentWithIdentifier:@"codex"  title:@"Codex"       command:@"codex"  installCommand:@"npm install -g @openai/codex" requiresNode:YES],
			[AgentInstallation agentWithIdentifier:@"antigravity" title:@"Antigravity" command:@"agy" installCommand:nil requiresNode:NO],
		];
	}
	return gAgents;
}

+ (BOOL)hasChecked    { return gHasChecked; }
+ (BOOL)nodeInstalled { return gNodeInstalled; }

+ (void)checkWithCompletion:(void(^)(void))completion
{
	if(gHasChecked && !gChecking)
		return completion ? completion() : (void)0;
	if(!gWaiting)
		gWaiting = [NSMutableArray array];
	if(completion)
		[gWaiting addObject:completion];
	if(!gChecking)
		[self runCheck];
}

+ (void)refresh
{
	if(!gChecking)
		[self runCheck];
}

// One line per command: name, tab, path, tab, first line of --version.
+ (void)runCheck
{
	gChecking = YES;
	NSMutableArray* names = [NSMutableArray arrayWithObject:@"npm"];
	for(AgentInstallation* agent in self.agents)
		[names addObject:agent.command];

	NSString* script = [NSString stringWithFormat:
		@"for c in %@; do p=$(command -v \"$c\" 2>/dev/null || true); "
		@"if [ -z \"$p\" ]; then case \"$c\" in "
		@"claude) [ -x \"$HOME/.local/bin/claude\" ] && p=\"$HOME/.local/bin/claude\";; "
		@"agy) [ -x \"$HOME/.gemini/bin/agy\" ] && p=\"$HOME/.gemini/bin/agy\";; esac; fi; "
		@"[ -n \"$p\" ] || continue; "
		@"v=$(\"$p\" --version 2>/dev/null </dev/null | head -n 1); "
		@"printf '%%s\\t%%s\\t%%s\\n' \"$c\" \"$p\" \"$v\"; done", [names componentsJoinedByString:@" "]];

	RunInLoginShell(script, kCheckTimeout, ^(int status, NSString* output){
		NSMutableDictionary* found = [NSMutableDictionary dictionary];
		for(NSString* line in [output componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet])
		{
			NSArray* fields = [line componentsSeparatedByString:@"\t"];
			if(fields.count == 3 && [fields[1] hasPrefix:@"/"])
				found[fields[0]] = fields;
		}

		gNodeInstalled = found[@"npm"] != nil;
		for(AgentInstallation* agent in self.agents)
		{
			NSArray* fields = found[agent.command];
			agent.installed = fields != nil;
			agent.path      = fields[1];
			agent.version   = [fields[2] length] ? fields[2] : nil;
		}
		gHasChecked = YES;
		gChecking   = NO;

		NSArray* blocks = gWaiting;
		gWaiting = nil;
		for(void(^block)(void) in blocks)
			block();
		[NSNotificationCenter.defaultCenter postNotificationName:AgentInstallationsDidChangeNotification object:self];
	});
}

+ (void)install:(AgentInstallation*)agent completion:(void(^)(BOOL success, NSString* output))completion
{
	RunInLoginShell(agent.installCommand, kInstallTimeout, ^(int status, NSString* output){
		[self checkWithCompletion:nil];
		[self refresh];
		completion(status == 0, output);
	});
}
@end
