#import "../src/AgentPty.h"

static NSString* RunUnderPty (NSString* command, unsigned short columns, unsigned short rows, int* status)
{
	NSMutableData* output = [NSMutableData data];
	__block BOOL done = NO;
	__block int exitStatus = -1;

	AgentPty* pty = [[AgentPty alloc] initWithCommand:command directory:NSTemporaryDirectory() environment:@{ @"AGENT_PTY_TEST": @"yes" }];
	pty.outputHandler = ^(NSData* data){ [output appendData:data]; };
	pty.exitHandler   = ^(int code){ exitStatus = code; done = YES; };
	OAK_ASSERT([pty launchWithColumns:columns rows:rows error:nil]);

	NSDate* limit = [NSDate dateWithTimeIntervalSinceNow:20];
	while(!done && [limit timeIntervalSinceNow] > 0)
		[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

	OAK_ASSERT(done);
	*status = exitStatus;
	return [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding];
}

void test_pty_output_and_status ()
{
	int status;
	NSString* output = RunUnderPty(@"printf 'marker-%s' \"$AGENT_PTY_TEST\"; exit 3", 80, 24, &status);
	OAK_ASSERT([output containsString:@"marker-yes"]);
	OAK_ASSERT_EQ(status, 3);
}

void test_pty_window_size_and_tty ()
{
	int status;
	NSString* output = RunUnderPty(@"printf 'size=%s term=%s tty=' \"$(stty size)\" \"$TERM\"; [ -t 0 ] && printf yes", 100, 40, &status);
	OAK_ASSERT([output containsString:@"size=40 100"]);
	OAK_ASSERT([output containsString:@"term=xterm-256color"]);
	OAK_ASSERT([output containsString:@"tty=yes"]);
	OAK_ASSERT_EQ(status, 0);
}

// After the agent exits, the pty must not touch a descriptor it no longer
// owns: a file opened meanwhile keeps working.
void test_pty_exit_leaves_other_descriptors_alone ()
{
	for(int i = 0; i < 5; ++i)
	{
		int status;
		RunUnderPty(@"printf done", 80, 24, &status);

		NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
		int fd = open(path.fileSystemRepresentation, O_RDWR|O_CREAT, 0600);
		OAK_ASSERT(fd != -1);
		[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
		OAK_ASSERT_EQ(write(fd, "ok", 2), 2);
		OAK_ASSERT_EQ(close(fd), 0);
		unlink(path.fileSystemRepresentation);
	}
}
