#import "../src/AnthropicSupport.h"

static NSArray* CollectEvents (NSArray<NSString*>* chunks)
{
	NSMutableArray* events = [NSMutableArray array];
	AnthropicEventStream* stream = [AnthropicEventStream new];
	stream.eventHandler = ^(NSDictionary* event){ [events addObject:event]; };
	for(NSString* chunk in chunks)
		[stream appendData:[chunk dataUsingEncoding:NSUTF8StringEncoding]];
	return events;
}

void test_event_stream_single_event ()
{
	NSArray* events = CollectEvents(@[ @"event: ping\ndata: {\"type\":\"ping\"}\n\n" ]);
	OAK_ASSERT_EQ(events.count, 1);
	OAK_ASSERT([events[0][@"type"] isEqualToString:@"ping"]);
}

void test_event_stream_split_across_chunks ()
{
	NSArray* events = CollectEvents(@[ @"event: content_block_delta\nda", @"ta: {\"type\":\"content_block_delta\",\"del", @"ta\":{\"text\":\"hi\"}}\n", @"\nevent: message_stop\ndata: {\"type\":\"message_stop\"}\n\n" ]);
	OAK_ASSERT_EQ(events.count, 2);
	OAK_ASSERT([events[0][@"delta"][@"text"] isEqualToString:@"hi"]);
	OAK_ASSERT([events[1][@"type"] isEqualToString:@"message_stop"]);
}

void test_event_stream_crlf_and_comments ()
{
	NSArray* events = CollectEvents(@[ @": keep-alive\r\n\r\nevent: x\r\ndata: {\"type\":\"a\"}\r\n\r\n" ]);
	OAK_ASSERT_EQ(events.count, 1);
	OAK_ASSERT([events[0][@"type"] isEqualToString:@"a"]);
}

void test_event_stream_utf8_split_inside_character ()
{
	// "\xC3\xA9" is e-acute; split its two bytes across chunks.
	NSMutableArray* events = [NSMutableArray array];
	AnthropicEventStream* stream = [AnthropicEventStream new];
	stream.eventHandler = ^(NSDictionary* event){ [events addObject:event]; };
	char const first[]  = "data: {\"text\":\"caf\xC3";
	char const second[] = "\xA9\"}\n\n";
	[stream appendData:[NSData dataWithBytes:first length:sizeof(first)-1]];
	[stream appendData:[NSData dataWithBytes:second length:sizeof(second)-1]];
	OAK_ASSERT_EQ(events.count, 1);
	OAK_ASSERT([events[0][@"text"] isEqualToString:@"caf\u00E9"]);
}

void test_event_stream_malformed_payload ()
{
	__block NSString* malformed;
	AnthropicEventStream* stream = [AnthropicEventStream new];
	stream.eventHandler     = ^(NSDictionary* event){ OAK_ASSERT(false); };
	stream.malformedHandler = ^(NSString* data){ malformed = data; };
	[stream appendData:[@"data: not json\n\n" dataUsingEncoding:NSUTF8StringEncoding]];
	OAK_ASSERT([malformed isEqualToString:@"not json"]);
}

void test_history_without_fallback_is_unchanged ()
{
	NSArray* content = @[ @{ @"type": @"thinking", @"thinking": @"" }, @{ @"type": @"text", @"text": @"a" }, @{ @"type": @"tool_use", @"id": @"t1" } ];
	OAK_ASSERT([AnthropicContentForHistory(content) isEqualToArray:content]);
}

void test_history_drops_declined_attempt_blocks ()
{
	NSArray* content = @[
		@{ @"type": @"thinking", @"thinking": @"" },
		@{ @"type": @"text", @"text": @"partial" },
		@{ @"type": @"tool_use", @"id": @"t1" },
		@{ @"type": @"something_new" },
		@{ @"type": @"fallback", @"from": @{ @"model": @"a" }, @"to": @{ @"model": @"b" } },
		@{ @"type": @"thinking", @"thinking": @"" },
		@{ @"type": @"tool_use", @"id": @"t2" },
	];
	NSArray* history = AnthropicContentForHistory(content);
	NSArray* types = [history valueForKey:@"type"];
	OAK_ASSERT([types isEqualToArray:(@[ @"text", @"fallback", @"thinking", @"tool_use" ])]);
	OAK_ASSERT([history[3][@"id"] isEqualToString:@"t2"]);
}

void test_history_keeps_earlier_fallback_blocks ()
{
	NSArray* content = @[
		@{ @"type": @"fallback" },
		@{ @"type": @"thinking" },
		@{ @"type": @"fallback" },
		@{ @"type": @"text", @"text": @"done" },
	];
	NSArray* types = [AnthropicContentForHistory(content) valueForKey:@"type"];
	OAK_ASSERT([types isEqualToArray:(@[ @"fallback", @"fallback", @"text" ])]);
}

void test_edit_unique_match ()
{
	NSString* error;
	OAK_ASSERT([AnthropicApplyEdit(@"one two three", @"two", @"2", NO, &error) isEqualToString:@"one 2 three"]);
}

void test_edit_ambiguous_match ()
{
	NSString* error;
	OAK_ASSERT(AnthropicApplyEdit(@"a b a", @"a", @"c", NO, &error) == nil);
	OAK_ASSERT([error containsString:@"2 times"]);
	OAK_ASSERT([AnthropicApplyEdit(@"a b a", @"a", @"c", YES, &error) isEqualToString:@"c b c"]);
}

void test_edit_missing_or_empty ()
{
	NSString* error;
	OAK_ASSERT(AnthropicApplyEdit(@"abc", @"x", @"y", NO, &error) == nil);
	OAK_ASSERT([error containsString:@"not found"]);
	OAK_ASSERT(AnthropicApplyEdit(@"abc", @"", @"y", NO, &error) == nil);
	OAK_ASSERT(AnthropicApplyEdit(@"abc", @"b", @"b", NO, &error) == nil);
}

void test_edit_is_literal ()
{
	NSString* error;
	OAK_ASSERT([AnthropicApplyEdit(@"x = a.*b;", @"a.*b", @"c", NO, &error) isEqualToString:@"x = c;"]);
}
