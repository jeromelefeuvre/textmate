#import "AgentPty.h"
#import <util.h>
#import <sys/ioctl.h>
#import <sys/wait.h>
#import <termios.h>
#import <os/log.h>

@interface AgentPty ()
{
	NSString* _command;
	NSString* _directory;
	NSDictionary<NSString*, NSString*>* _environment;

	pid_t _pid;
	int _master;
	dispatch_source_t _readSource;
	dispatch_source_t _exitSource;
}
@end

@implementation AgentPty
- (instancetype)initWithCommand:(NSString*)command directory:(NSString*)directory environment:(NSDictionary<NSString*, NSString*>*)environment
{
	if(self = [super init])
	{
		_command     = command;
		_directory   = directory;
		_environment = environment;
		_pid         = -1;
		_master      = -1;
	}
	return self;
}

- (void)dealloc
{
	[self terminate];
}

- (BOOL)isRunning
{
	return _pid > 0;
}

static char* CopyString (NSString* string)
{
	return strdup(string.fileSystemRepresentation ?: "");
}

- (BOOL)launchWithColumns:(unsigned short)columns rows:(unsigned short)rows error:(NSError**)error
{
	if(_pid > 0)
		return YES;

	NSMutableDictionary<NSString*, NSString*>* environment = [NSProcessInfo.processInfo.environment mutableCopy];
	[environment addEntriesFromDictionary:_environment];
	environment[@"TERM"]         = @"xterm-256color";
	environment[@"COLORTERM"]    = @"truecolor";
	environment[@"TERM_PROGRAM"] = @"TextMate";
	if(!environment[@"LANG"])
		environment[@"LANG"] = @"en_US.UTF-8";

	NSString* shell = environment[@"SHELL"].length ? environment[@"SHELL"] : @"/bin/zsh";

	// Everything the child needs is built before fork(): after it, only
	// async-signal-safe calls are allowed in a multithreaded process.
	char* argv[] = { CopyString(shell), strdup("-l"), strdup("-i"), strdup("-c"), CopyString(_command), NULL };
	std::vector<char*> envp;
	for(NSString* key in environment)
		envp.push_back(strdup([NSString stringWithFormat:@"%@=%@", key, environment[key]].UTF8String));
	envp.push_back(NULL);
	char* directory = CopyString(_directory ?: NSHomeDirectory());

	struct winsize size = { .ws_row = rows, .ws_col = columns };
	int master = -1;
	pid_t pid = forkpty(&master, NULL, NULL, &size);
	if(pid == 0)
	{
		chdir(directory);
		execve(argv[0], argv, envp.data());
		_exit(127);
	}

	int forkError = errno;
	for(char* str : argv)
		free(str);
	for(char* str : envp)
		free(str);
	free(directory);

	if(pid < 0)
	{
		if(error)
			*error = [NSError errorWithDomain:NSPOSIXErrorDomain code:forkError userInfo:nil];
		return NO;
	}

	_pid    = pid;
	_master = master;
	fcntl(_master, F_SETFL, fcntl(_master, F_GETFL) | O_NONBLOCK);
	fcntl(_master, F_SETFD, FD_CLOEXEC);

	__weak AgentPty* weakSelf = self;
	_readSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, _master, 0, dispatch_get_main_queue());
	dispatch_source_set_event_handler(_readSource, ^{
		[weakSelf readAvailableData];
	});
	int fd = _master;
	dispatch_source_set_cancel_handler(_readSource, ^{
		close(fd);
	});
	dispatch_resume(_readSource);

	_exitSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
	dispatch_source_set_event_handler(_exitSource, ^{
		[weakSelf processDidExit];
	});
	dispatch_resume(_exitSource);
	return YES;
}

- (void)readAvailableData
{
	if(_master == -1)
		return; // already closed: the descriptor number may belong to someone else now
	char buffer[65536];
	NSMutableData* data = [NSMutableData data];
	while(true)
	{
		ssize_t len = read(_master, buffer, sizeof(buffer));
		if(len > 0)
		{
			[data appendBytes:buffer length:len];
			continue;
		}
		if(len < 0 && errno == EINTR)
			continue;
		if(len == 0 || (len < 0 && errno != EAGAIN))
		{
			// EIO: every process holding the terminal is gone. The read
			// source's cancel handler closes the descriptor; forget it now.
			if(_readSource)
				dispatch_source_cancel(_readSource);
			else
				close(_master);
			_readSource = nil;
			_master     = -1;
		}
		break;
	}
	if(data.length && self.outputHandler)
		self.outputHandler(data);
}

- (void)processDidExit
{
	int status = 0;
	if(_pid > 0 && waitpid(_pid, &status, WNOHANG) <= 0)
		status = 0;
	[self readAvailableData];
	[self tearDown];
	if(self.exitHandler)
		self.exitHandler(WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status));
}

- (void)tearDown
{
	if(_exitSource)
		dispatch_source_cancel(_exitSource);
	_exitSource = nil;
	if(_readSource)
		dispatch_source_cancel(_readSource);
	else if(_master != -1)
		close(_master);
	_readSource = nil;
	_master     = -1;
	_pid        = -1;
}

- (void)writeData:(NSData*)data
{
	if(_master == -1)
		return;

	char const* bytes = (char const*)data.bytes;
	size_t remaining  = data.length;
	while(remaining)
	{
		ssize_t len = write(_master, bytes, remaining);
		if(len > 0)
		{
			bytes += len;
			remaining -= len;
		}
		else if(len < 0 && errno == EAGAIN)
		{
			// The child is not reading; wait briefly rather than drop keystrokes.
			fd_set set;
			FD_ZERO(&set);
			FD_SET(_master, &set);
			struct timeval timeout = { .tv_sec = 1 };
			if(select(_master + 1, NULL, &set, NULL, &timeout) <= 0)
				break;
		}
		else if(!(len < 0 && errno == EINTR))
		{
			break;
		}
	}
}

- (void)resizeToColumns:(unsigned short)columns rows:(unsigned short)rows
{
	if(_master == -1 || !columns || !rows)
		return;
	struct winsize size = { .ws_row = rows, .ws_col = columns };
	ioctl(_master, TIOCSWINSZ, &size);
}

- (void)terminate
{
	if(_pid > 0)
	{
		killpg(_pid, SIGHUP);
		pid_t pid = _pid;
		// A child ignoring SIGHUP gets SIGKILL shortly after.
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
			if(waitpid(pid, NULL, WNOHANG) == 0)
			{
				killpg(pid, SIGKILL);
				waitpid(pid, NULL, 0);
			}
		});
	}
	self.exitHandler = nil;
	[self tearDown];
}
@end
