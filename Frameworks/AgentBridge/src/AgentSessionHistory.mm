#import "AgentSessionHistory.h"

@interface AgentPreviousSession ()
@property (nonatomic, readwrite) NSString* identifier;
@property (nonatomic, readwrite) NSString* title;
@property (nonatomic, readwrite) NSDate* date;
@end

@implementation AgentPreviousSession
@end

NSString* AgentClaudeDirectory ()
{
	NSString* configured = NSProcessInfo.processInfo.environment[@"CLAUDE_CONFIG_DIR"];
	return configured.length ? configured.stringByExpandingTildeInPath : [NSHomeDirectory() stringByAppendingPathComponent:@".claude"];
}

NSString* AgentClaudeProjectFolderName (NSString* projectPath)
{
	static NSRegularExpression* const regex = [NSRegularExpression regularExpressionWithPattern:@"[^A-Za-z0-9]" options:0 error:nil];
	return [regex stringByReplacingMatchesInString:projectPath options:0 range:NSMakeRange(0, projectPath.length) withTemplate:@"-"];
}

static NSString* SingleLine (NSString* text)
{
	NSArray* words = [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	NSString* line = [[words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
	return line.length > 80 ? [[line substringToIndex:79] stringByAppendingString:@"…"] : line;
}

BOOL AgentIsClaudeSessionIdentifier (NSString* identifier)
{
	static NSRegularExpression* const regex = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9-]{1,64}$" options:0 error:nil];
	return [identifier isKindOfClass:[NSString class]] && [regex firstMatchInString:identifier options:0 range:NSMakeRange(0, identifier.length)] != nil;
}

BOOL AgentClaudeCodeSessionExists (NSString* projectPath, NSString* claudeDirectory, NSString* identifier)
{
	if(!AgentIsClaudeSessionIdentifier(identifier))
		return NO;
	for(NSString* path in @[ projectPath, projectPath.stringByResolvingSymlinksInPath ])
	{
		NSString* folder = [[claudeDirectory stringByAppendingPathComponent:@"projects"] stringByAppendingPathComponent:AgentClaudeProjectFolderName(path)];
		if([NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:[identifier stringByAppendingPathExtension:@"jsonl"]]])
			return YES;
	}
	return NO;
}

NSString* AgentTabTitleForPrompt (NSString* prompt)
{
	NSArray* words = [[prompt componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
	NSString* line = [words componentsJoinedByString:@" "];
	if(line.length <= 28)
		return line;
	NSRange space = [line rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(0, 28)];
	NSUInteger end = space.location != NSNotFound && space.location >= 12 ? space.location : 27;
	return [[line substringToIndex:end] stringByAppendingString:@"\u2026"];
}

// The text the user typed, not a tool result or a command Claude Code
// recorded for itself.
static NSString* UserText (NSDictionary* entry)
{
	if([entry[@"isMeta"] boolValue])
		return nil;
	id content = [entry[@"message"] isKindOfClass:[NSDictionary class]] ? entry[@"message"][@"content"] : nil;
	NSString* text = nil;
	if([content isKindOfClass:[NSString class]])
		text = content;
	else if([content isKindOfClass:[NSArray class]])
	{
		for(NSDictionary* part in content)
		{
			if([part isKindOfClass:[NSDictionary class]] && [part[@"type"] isEqual:@"text"] && [part[@"text"] isKindOfClass:[NSString class]])
				return [part[@"text"] hasPrefix:@"<"] ? nil : part[@"text"];
		}
	}
	return [text hasPrefix:@"<"] || [text hasPrefix:@"Caveat:"] ? nil : text;
}

static NSString* SessionTitle (NSString* path)
{
	NSData* data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
	NSString* contents = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
	if(!contents)
		return nil;

	NSString* customTitle = nil, *generatedTitle = nil, *firstUserText = nil;
	for(NSString* line in [contents componentsSeparatedByString:@"\n"])
	{
		BOOL interesting = [line containsString:@"\"custom-title\""] || [line containsString:@"\"ai-title\""] || (!firstUserText && [line containsString:@"\"user\""]);
		if(!interesting)
			continue;
		NSDictionary* entry = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
		if(![entry isKindOfClass:[NSDictionary class]])
			continue;
		NSString* type = entry[@"type"];
		if([type isEqual:@"custom-title"] && [entry[@"customTitle"] isKindOfClass:[NSString class]])
			customTitle = entry[@"customTitle"];
		else if([type isEqual:@"ai-title"] && [entry[@"aiTitle"] isKindOfClass:[NSString class]])
			generatedTitle = entry[@"aiTitle"];
		else if([type isEqual:@"user"] && !firstUserText)
			firstUserText = UserText(entry);
	}
	NSString* title = customTitle.length ? customTitle : (generatedTitle.length ? generatedTitle : firstUserText);
	return title.length ? SingleLine(title) : nil;
}

NSArray<AgentPreviousSession*>* AgentClaudeCodeSessions (NSString* projectPath, NSString* claudeDirectory, NSUInteger limit)
{
	NSString* folder = [[claudeDirectory stringByAppendingPathComponent:@"projects"] stringByAppendingPathComponent:AgentClaudeProjectFolderName(projectPath)];
	NSURL* folderURL = [NSURL fileURLWithPath:folder isDirectory:YES];
	NSArray<NSURL*>* files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folderURL includingPropertiesForKeys:@[ NSURLContentModificationDateKey ] options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];

	NSMutableArray<NSDictionary*>* candidates = [NSMutableArray array];
	for(NSURL* url in files)
	{
		if(![url.pathExtension isEqualToString:@"jsonl"])
			continue;
		NSDate* date = nil;
		[url getResourceValue:&date forKey:NSURLContentModificationDateKey error:nil];
		[candidates addObject:@{ @"url": url, @"date": date ?: NSDate.distantPast }];
	}
	[candidates sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"date" ascending:NO] ]];

	NSMutableArray<AgentPreviousSession*>* sessions = [NSMutableArray array];
	for(NSDictionary* candidate in candidates)
	{
		if(sessions.count == limit)
			break;
		NSURL* url = candidate[@"url"];
		NSString* title = SessionTitle(url.path);
		if(!title) // nothing the user wrote: an empty session
			continue;
		NSString* identifier = url.lastPathComponent.stringByDeletingPathExtension;
		if(!AgentIsClaudeSessionIdentifier(identifier))
			continue;
		AgentPreviousSession* session = [AgentPreviousSession new];
		session.identifier = identifier;
		session.title      = title;
		session.date       = candidate[@"date"];
		[sessions addObject:session];
	}
	return sessions;
}
