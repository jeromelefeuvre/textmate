#import "AnthropicSupport.h"

@interface AnthropicEventStream ()
{
	NSMutableData* _pending; // bytes after the last complete line
	NSMutableString* _data;  // data: lines of the event being read
}
@end

@implementation AnthropicEventStream
- (instancetype)init
{
	if(self = [super init])
	{
		_pending = [NSMutableData data];
		_data    = [NSMutableString string];
	}
	return self;
}

- (void)appendData:(NSData*)data
{
	[_pending appendData:data];

	char const* bytes = (char const*)_pending.bytes;
	NSUInteger length = _pending.length, lineStart = 0;
	for(NSUInteger i = 0; i < length; ++i)
	{
		if(bytes[i] != '\n')
			continue;
		NSUInteger lineEnd = i > lineStart && bytes[i-1] == '\r' ? i-1 : i;
		NSString* line = [[NSString alloc] initWithBytes:bytes + lineStart length:lineEnd - lineStart encoding:NSUTF8StringEncoding] ?: @"";
		[self handleLine:line];
		lineStart = i + 1;
	}
	[_pending replaceBytesInRange:NSMakeRange(0, lineStart) withBytes:NULL length:0];
}

- (void)handleLine:(NSString*)line
{
	if(line.length == 0)
		return [self dispatch];
	if(![line hasPrefix:@"data:"])
		return; // event:, id:, retry: and comments; the JSON carries its own type

	NSString* value = [line substringFromIndex:5];
	if([value hasPrefix:@" "])
		value = [value substringFromIndex:1];
	if(_data.length)
		[_data appendString:@"\n"];
	[_data appendString:value];
}

- (void)dispatch
{
	if(!_data.length)
		return;
	NSString* payload = [_data copy];
	[_data setString:@""];

	id event = [NSJSONSerialization JSONObjectWithData:[payload dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
	if([event isKindOfClass:[NSDictionary class]])
	{
		if(self.eventHandler)
			self.eventHandler(event);
	}
	else if(self.malformedHandler)
	{
		self.malformedHandler(payload);
	}
}
@end

NSArray<NSDictionary*>* AnthropicContentForHistory (NSArray<NSDictionary*>* content)
{
	NSUInteger lastFallback = NSNotFound;
	for(NSUInteger i = 0; i < content.count; ++i)
	{
		if([content[i][@"type"] isEqual:@"fallback"])
			lastFallback = i;
	}
	if(lastFallback == NSNotFound)
		return content;

	NSMutableArray* result = [NSMutableArray array];
	for(NSUInteger i = 0; i < content.count; ++i)
	{
		NSString* type = content[i][@"type"];
		if(i < lastFallback && ![type isEqual:@"text"] && ![type isEqual:@"fallback"])
			continue;
		[result addObject:content[i]];
	}
	return result;
}

NSString* AnthropicApplyEdit (NSString* contents, NSString* oldString, NSString* newString, BOOL replaceAll, NSString** errorMessage)
{
	if(!oldString.length)
	{
		*errorMessage = @"old_string is empty; use write_file to create or replace a whole file.";
		return nil;
	}
	if([oldString isEqualToString:newString])
	{
		*errorMessage = @"old_string and new_string are identical.";
		return nil;
	}

	NSUInteger matches = 0;
	NSRange searchRange = NSMakeRange(0, contents.length);
	while(true)
	{
		NSRange found = [contents rangeOfString:oldString options:NSLiteralSearch range:searchRange];
		if(found.location == NSNotFound)
			break;
		++matches;
		searchRange = NSMakeRange(NSMaxRange(found), contents.length - NSMaxRange(found));
	}

	if(matches == 0)
	{
		*errorMessage = @"old_string was not found in the file. Read the file again and copy the text exactly, including whitespace.";
		return nil;
	}
	if(matches > 1 && !replaceAll)
	{
		*errorMessage = [NSString stringWithFormat:@"old_string occurs %lu times. Include more surrounding text to make it unique, or set replace_all.", matches];
		return nil;
	}
	return [contents stringByReplacingOccurrencesOfString:oldString withString:newString options:NSLiteralSearch range:NSMakeRange(0, contents.length)];
}
