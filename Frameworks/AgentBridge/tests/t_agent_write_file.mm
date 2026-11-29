#import "../src/AgentEditorContext.h"
#import <sys/stat.h>

static NSString* MakeTemporaryDirectory ()
{
	NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"agent-write-%@", NSUUID.UUID.UUIDString]];
	[NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
	return path;
}

void test_write_follows_symbolic_link ()
{
	NSString* dir    = MakeTemporaryDirectory();
	NSString* target = [dir stringByAppendingPathComponent:@"docs/README.md"];
	NSString* link   = [dir stringByAppendingPathComponent:@"README.md"];
	[NSFileManager.defaultManager createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
	[@"old" writeToFile:target atomically:YES encoding:NSUTF8StringEncoding error:nil];
	[NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:@"docs/README.md" error:nil];

	OAK_ASSERT(AgentWriteFile(link, @"new", nil));

	NSDictionary* linkAttributes = [NSFileManager.defaultManager attributesOfItemAtPath:link error:nil];
	OAK_ASSERT([linkAttributes[NSFileType] isEqualToString:NSFileTypeSymbolicLink]);
	OAK_ASSERT([[NSString stringWithContentsOfFile:target encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"new"]);
	[NSFileManager.defaultManager removeItemAtPath:dir error:nil];
}

void test_write_keeps_permissions ()
{
	NSString* dir  = MakeTemporaryDirectory();
	NSString* path = [dir stringByAppendingPathComponent:@"run.sh"];
	[@"#!/bin/sh\n" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
	chmod(path.fileSystemRepresentation, 0755);

	OAK_ASSERT(AgentWriteFile(path, @"#!/bin/sh\necho hi\n", nil));

	struct stat sb;
	OAK_ASSERT_EQ(stat(path.fileSystemRepresentation, &sb), 0);
	OAK_ASSERT_EQ(sb.st_mode & 0777, 0755);
	[NSFileManager.defaultManager removeItemAtPath:dir error:nil];
}

void test_write_creates_parent_directories ()
{
	NSString* dir  = MakeTemporaryDirectory();
	NSString* path = [dir stringByAppendingPathComponent:@"a/b/new.txt"];
	OAK_ASSERT(AgentWriteFile(path, @"x", nil));
	OAK_ASSERT([[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"x"]);
	[NSFileManager.defaultManager removeItemAtPath:dir error:nil];
}
