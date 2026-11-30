#import "GeminiHTTP.h"

static NSUInteger const kMaxHeaderBytes = 64 * 1024;
static NSUInteger const kMaxBodyBytes   = 64 * 1024 * 1024; // openDiff carries whole files

@interface GeminiHTTPRequest ()
@property (nonatomic, readwrite) NSString* method;
@property (nonatomic, readwrite) NSString* path;
@property (nonatomic, readwrite) NSDictionary<NSString*, NSString*>* headers;
@property (nonatomic, readwrite) NSData* body;
@end

@implementation GeminiHTTPRequest
@end

GeminiHTTPParseResult GeminiHTTPParseRequest (NSMutableData* buffer, GeminiHTTPRequest** request)
{
	NSData* separator = [NSData dataWithBytes:"\r\n\r\n" length:4];
	NSRange end = [buffer rangeOfData:separator options:0 range:NSMakeRange(0, MIN(buffer.length, kMaxHeaderBytes))];
	if(end.location == NSNotFound)
		return buffer.length >= kMaxHeaderBytes ? GeminiHTTPParseInvalid : GeminiHTTPParseIncomplete;

	NSString* head = [[NSString alloc] initWithData:[buffer subdataWithRange:NSMakeRange(0, end.location)] encoding:NSUTF8StringEncoding];
	NSArray<NSString*>* lines = [head componentsSeparatedByString:@"\r\n"];
	NSArray<NSString*>* requestLine = [lines.firstObject componentsSeparatedByString:@" "];
	if(!head || requestLine.count != 3 || ![requestLine[2] hasPrefix:@"HTTP/1."])
		return GeminiHTTPParseInvalid;

	NSMutableDictionary* headers = [NSMutableDictionary dictionary];
	for(NSString* line in [lines subarrayWithRange:NSMakeRange(1, lines.count - 1)])
	{
		NSRange colon = [line rangeOfString:@":"];
		if(colon.location == NSNotFound || colon.location == 0)
			return GeminiHTTPParseInvalid;
		NSString* name  = [[line substringToIndex:colon.location] lowercaseString];
		NSString* value = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		headers[name] = value;
	}

	if(headers[@"transfer-encoding"])
		return GeminiHTTPParseInvalid; // not sent by the MCP client

	NSUInteger bodyLength = 0;
	if(NSString* contentLength = headers[@"content-length"])
	{
		NSScanner* scanner = [NSScanner scannerWithString:contentLength];
		unsigned long long value;
		if(![scanner scanUnsignedLongLong:&value] || !scanner.isAtEnd || value > kMaxBodyBytes)
			return GeminiHTTPParseInvalid;
		bodyLength = (NSUInteger)value;
	}

	NSUInteger bodyStart = NSMaxRange(end);
	if(buffer.length < bodyStart + bodyLength)
		return GeminiHTTPParseIncomplete;

	GeminiHTTPRequest* result = [GeminiHTTPRequest new];
	result.method  = requestLine[0];
	result.path    = [requestLine[1] componentsSeparatedByString:@"?"].firstObject;
	result.headers = headers;
	result.body    = [buffer subdataWithRange:NSMakeRange(bodyStart, bodyLength)];
	[buffer replaceBytesInRange:NSMakeRange(0, bodyStart + bodyLength) withBytes:NULL length:0];

	*request = result;
	return GeminiHTTPParseComplete;
}

NSData* GeminiHTTPResponse (NSInteger status, NSDictionary<NSString*, NSString*>* headers, NSData* body)
{
	NSMutableString* head = [NSMutableString stringWithFormat:@"HTTP/1.1 %ld %@\r\n", status, [[NSHTTPURLResponse localizedStringForStatusCode:status] capitalizedString]];
	for(NSString* name in headers)
		[head appendFormat:@"%@: %@\r\n", name, headers[name]];
	[head appendFormat:@"Content-Length: %lu\r\n\r\n", body.length];

	NSMutableData* response = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
	if(body)
		[response appendData:body];
	return response;
}

NSString* GeminiTruncateUTF8 (NSString* text, NSUInteger maxBytes)
{
	if([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= maxBytes)
		return text;

	__block NSUInteger bytes = 0, end = 0;
	[text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString* character, NSRange range, NSRange enclosingRange, BOOL* stop){
		NSUInteger size = [character lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
		if(bytes + size > maxBytes)
			return (void)(*stop = YES);
		bytes += size;
		end = NSMaxRange(range);
	}];
	return [text substringToIndex:end];
}
