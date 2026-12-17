#import "AgentShell.h"

static NSString* const kStartMarker = @"__TEXTMATE_PATH_START__";
static NSString* const kEndMarker   = @"__TEXTMATE_PATH_END__";

NSString* AgentShellPath ()
{
	NSString* shell = NSProcessInfo.processInfo.environment[@"SHELL"];
	return shell.length ? shell : @"/bin/zsh";
}

// rc files may print around the markers.
NSString* AgentShellPathFromOutput (NSString* output)
{
	NSRange start = [output rangeOfString:kStartMarker options:NSBackwardsSearch];
	if(start.location == NSNotFound)
		return nil;
	NSUInteger from = NSMaxRange(start);
	NSRange end = [output rangeOfString:kEndMarker options:0 range:NSMakeRange(from, output.length - from)];
	if(end.location == NSNotFound)
		return nil;
	NSString* path = [output substringWithRange:NSMakeRange(from, end.location - from)];
	return [path containsString:@"/"] ? path : nil;
}

static NSString* InteractivePath ()
{
	NSPipe* pipe = [NSPipe pipe];
	NSTask* task = [NSTask new];
	task.executableURL  = [NSURL fileURLWithPath:AgentShellPath()];
	task.arguments      = @[ @"-l", @"-i", @"-c", [NSString stringWithFormat:@"printf '%%s%%s%%s' '%@' \"$PATH\" '%@'", kStartMarker, kEndMarker] ];
	task.standardOutput = pipe;
	task.standardError  = NSFileHandle.fileHandleWithNullDevice;
	task.standardInput  = NSFileHandle.fileHandleWithNullDevice;
	task.currentDirectoryURL = [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
	if(![task launchAndReturnError:nil])
		return nil;

	__block NSData* data = nil;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		data = [pipe.fileHandleForReading readDataToEndOfFile];
		dispatch_semaphore_signal(done);
	});
	if(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0)
	{
		kill(-task.processIdentifier, SIGKILL); // an interactive shell leads its own process group
		[task terminate];
		return nil;
	}
	[task waitUntilExit];
	return AgentShellPathFromOutput([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
}

NSDictionary<NSString*, NSString*>* AgentShellEnvironment ()
{
	static NSDictionary* environment;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSMutableDictionary* result = [NSProcessInfo.processInfo.environment mutableCopy];
		if(NSString* path = InteractivePath())
			result[@"PATH"] = path;
		environment = result;
	});
	return environment;
}

void AgentWarmShellEnvironment ()
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		AgentShellEnvironment();
	});
}
