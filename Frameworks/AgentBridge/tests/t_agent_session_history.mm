#import "../src/AgentSessionHistory.h"

static NSString* MakeClaudeDirectory ()
{
	NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"claude-history-%@", NSUUID.UUID.UUIDString]];
	[NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
	return path;
}

static void WriteSession (NSString* claudeDirectory, NSString* project, NSString* identifier, NSArray<NSString*>* lines, NSTimeInterval age)
{
	NSString* folder = [[claudeDirectory stringByAppendingPathComponent:@"projects"] stringByAppendingPathComponent:AgentClaudeProjectFolderName(project)];
	[NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
	NSString* path = [folder stringByAppendingPathComponent:[identifier stringByAppendingPathExtension:@"jsonl"]];
	[[lines componentsJoinedByString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
	[NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-age] } ofItemAtPath:path error:nil];
}

void test_claude_project_folder_name ()
{
	OAK_ASSERT([AgentClaudeProjectFolderName(@"/Users/me/My Projects/tm.app") isEqualToString:@"-Users-me-My-Projects-tm-app"]);
}

void test_claude_sessions_titles_and_order ()
{
	NSString* claude  = MakeClaudeDirectory();
	NSString* project = @"/Users/me/proj";

	WriteSession(claude, project, @"old", @[
		@"{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"first   question\\nwith two lines\"}}",
	], 300);
	WriteSession(claude, project, @"generated", @[
		@"{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"what time is it\"}]}}",
		@"{\"type\":\"ai-title\",\"aiTitle\":\"Time question\"}",
	], 200);
	WriteSession(claude, project, @"renamed", @[
		@"{\"type\":\"ai-title\",\"aiTitle\":\"Generated\"}",
		@"{\"type\":\"custom-title\",\"customTitle\":\"My name\"}",
	], 100);
	WriteSession(claude, project, @"empty", @[
		@"{\"type\":\"user\",\"isMeta\":true,\"message\":{\"role\":\"user\",\"content\":\"<command-name>/clear</command-name>\"}}",
	], 50);

	NSArray<AgentPreviousSession*>* sessions = AgentClaudeCodeSessions(project, claude, 10);
	OAK_ASSERT_EQ(sessions.count, 3);
	OAK_ASSERT([sessions[0].identifier isEqualToString:@"renamed"]);
	OAK_ASSERT([sessions[0].title isEqualToString:@"My name"]);
	OAK_ASSERT([sessions[1].title isEqualToString:@"Time question"]);
	OAK_ASSERT([sessions[2].title isEqualToString:@"first question with two lines"]);

	OAK_ASSERT_EQ(AgentClaudeCodeSessions(project, claude, 2).count, 2);
	OAK_ASSERT_EQ(AgentClaudeCodeSessions(@"/Users/me/other", claude, 10).count, 0);
	[NSFileManager.defaultManager removeItemAtPath:claude error:nil];
}

void test_tab_title_for_prompt ()
{
	OAK_ASSERT([AgentTabTitleForPrompt(@"  explain\n ls  ") isEqualToString:@"explain ls"]);
	OAK_ASSERT([AgentTabTitleForPrompt(@"explique-moi la commande ls avec un exemple en bash") isEqualToString:@"explique-moi la commande ls\u2026"]);
	OAK_ASSERT(AgentTabTitleForPrompt(@"averyveryveryverylongwordwithoutanyspacesatall").length == 28);
}

void test_claude_session_exists ()
{
	NSString* claude  = MakeClaudeDirectory();
	NSString* project = @"/Users/me/proj";
	WriteSession(claude, project, @"abc", @[ @"{\"type\":\"ai-title\",\"aiTitle\":\"x\"}" ], 0);
	OAK_ASSERT(AgentClaudeCodeSessionExists(project, claude, @"abc"));
	OAK_ASSERT(!AgentClaudeCodeSessionExists(project, claude, @"other"));
	OAK_ASSERT(!AgentClaudeCodeSessionExists(project, claude, nil));
	OAK_ASSERT(!AgentClaudeCodeSessionExists(project, claude, @"../abc"));
	[NSFileManager.defaultManager removeItemAtPath:claude error:nil];
}

void test_claude_session_identifier ()
{
	OAK_ASSERT(AgentIsClaudeSessionIdentifier(@"ca69e591-ee84-42ef-b616-82349870a656"));
	OAK_ASSERT(!AgentIsClaudeSessionIdentifier(@"x;open -a Calculator"));
	OAK_ASSERT(!AgentIsClaudeSessionIdentifier(@"$(id)"));
	OAK_ASSERT(!AgentIsClaudeSessionIdentifier(@""));
	OAK_ASSERT(!AgentIsClaudeSessionIdentifier(nil));

	NSString* claude  = MakeClaudeDirectory();
	NSString* project = @"/Users/me/proj";
	WriteSession(claude, project, @"x;touch pwned", @[ @"{\"type\":\"ai-title\",\"aiTitle\":\"bad\"}" ], 0);
	WriteSession(claude, project, @"good-id", @[ @"{\"type\":\"ai-title\",\"aiTitle\":\"ok\"}" ], 10);
	NSArray<AgentPreviousSession*>* sessions = AgentClaudeCodeSessions(project, claude, 10);
	OAK_ASSERT_EQ(sessions.count, 1);
	OAK_ASSERT([sessions[0].identifier isEqualToString:@"good-id"]);
	OAK_ASSERT(!AgentClaudeCodeSessionExists(project, claude, @"x;touch pwned"));
	[NSFileManager.defaultManager removeItemAtPath:claude error:nil];
}
