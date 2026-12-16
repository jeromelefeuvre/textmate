#import "AgentCustomAgents.h"
#import "Keys.h"

NSString* const AgentCustomAgentKindACP      = @"acp";
NSString* const AgentCustomAgentKindTerminal = @"terminal";

static NSString* Trimmed (id value)
{
	return [value isKindOfClass:[NSString class]] ? [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
}

NSString* AgentCustomAgentDefaultName (NSString* command)
{
	for(NSString* word in [command componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet])
	{
		NSString* name = [word stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"'\""]];
		if(!name.length || [name hasPrefix:@"-"] || [@[ @"npx", @"bunx", @"pnpx", @"uvx", @"env" ] containsObject:name.lastPathComponent])
			continue;
		return name.lastPathComponent;
	}
	return @"Custom agent";
}

NSArray<NSDictionary*>* AgentCustomAgents ()
{
	NSUserDefaults* defaults = NSUserDefaults.standardUserDefaults;
	NSArray* stored = [defaults arrayForKey:kUserDefaultsCustomAgentsKey];
	if(!stored)
	{
		NSString* command = Trimmed([defaults stringForKey:kUserDefaultsAgentCommandKey]);
		if(!command.length)
			return @[ ];
		NSString* name = AgentCustomAgentDefaultName(command);
		stored = @[ @{ @"identifier": @"acp", @"name": name, @"command": command, @"kind": AgentCustomAgentKindACP } ];
		[defaults setObject:stored forKey:kUserDefaultsCustomAgentsKey];
		[defaults removeObjectForKey:kUserDefaultsAgentCommandKey];
	}

	NSMutableArray* agents = [NSMutableArray array];
	for(NSDictionary* entry in stored)
	{
		if(![entry isKindOfClass:[NSDictionary class]] || !Trimmed(entry[@"identifier"]).length)
			continue;
		NSString* kind = [entry[@"kind"] isEqual:AgentCustomAgentKindTerminal] ? AgentCustomAgentKindTerminal : AgentCustomAgentKindACP;
		[agents addObject:@{ @"identifier": entry[@"identifier"], @"name": Trimmed(entry[@"name"]), @"command": Trimmed(entry[@"command"]), @"kind": kind }];
	}
	return agents;
}

void AgentSetCustomAgents (NSArray<NSDictionary*>* agents)
{
	[NSUserDefaults.standardUserDefaults setObject:agents forKey:kUserDefaultsCustomAgentsKey];
}

NSDictionary* AgentNewCustomAgent ()
{
	return @{ @"identifier": [@"custom-" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString], @"name": @"", @"command": @"", @"kind": AgentCustomAgentKindACP };
}
