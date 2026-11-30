#import "../src/GeminiHTTP.h"

static NSMutableData* Bytes (NSString* string)
{
	return [[string dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
}

void test_http_post_with_body ()
{
	NSMutableData* buffer = Bytes(@"POST /mcp?x=1 HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer abc\r\nContent-Length: 5\r\n\r\nhello");
	GeminiHTTPRequest* request;
	OAK_ASSERT(GeminiHTTPParseRequest(buffer, &request) == GeminiHTTPParseComplete);
	OAK_ASSERT([request.method isEqualToString:@"POST"]);
	OAK_ASSERT([request.path isEqualToString:@"/mcp"]);
	OAK_ASSERT([request.headers[@"authorization"] isEqualToString:@"Bearer abc"]);
	OAK_ASSERT([[[NSString alloc] initWithData:request.body encoding:NSUTF8StringEncoding] isEqualToString:@"hello"]);
	OAK_ASSERT_EQ(buffer.length, 0);
}

void test_http_incomplete_then_complete ()
{
	NSMutableData* buffer = Bytes(@"POST /mcp HTTP/1.1\r\nContent-Length: 4\r\n\r\nab");
	GeminiHTTPRequest* request;
	OAK_ASSERT(GeminiHTTPParseRequest(buffer, &request) == GeminiHTTPParseIncomplete);
	[buffer appendData:Bytes(@"cd")];
	OAK_ASSERT(GeminiHTTPParseRequest(buffer, &request) == GeminiHTTPParseComplete);
	OAK_ASSERT_EQ(request.body.length, 4);
}

void test_http_two_requests_on_one_connection ()
{
	NSMutableData* buffer = Bytes(@"GET /mcp HTTP/1.1\r\nAccept: text/event-stream\r\n\r\nPOST /mcp HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}");
	GeminiHTTPRequest* first;
	GeminiHTTPRequest* second;
	OAK_ASSERT(GeminiHTTPParseRequest(buffer, &first) == GeminiHTTPParseComplete);
	OAK_ASSERT([first.method isEqualToString:@"GET"]);
	OAK_ASSERT_EQ(first.body.length, 0);
	OAK_ASSERT(GeminiHTTPParseRequest(buffer, &second) == GeminiHTTPParseComplete);
	OAK_ASSERT([second.method isEqualToString:@"POST"]);
	OAK_ASSERT_EQ(buffer.length, 0);
}

void test_http_rejects_malformed ()
{
	GeminiHTTPRequest* request;
	OAK_ASSERT(GeminiHTTPParseRequest(Bytes(@"garbage\r\n\r\n"), &request) == GeminiHTTPParseInvalid);
	OAK_ASSERT(GeminiHTTPParseRequest(Bytes(@"POST /mcp HTTP/1.1\r\nContent-Length: x\r\n\r\n"), &request) == GeminiHTTPParseInvalid);
	OAK_ASSERT(GeminiHTTPParseRequest(Bytes(@"POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), &request) == GeminiHTTPParseInvalid);
}

void test_http_response_has_length ()
{
	NSData* response = GeminiHTTPResponse(200, @{ @"Content-Type": @"application/json" }, [@"{}" dataUsingEncoding:NSUTF8StringEncoding]);
	NSString* text = [[NSString alloc] initWithData:response encoding:NSUTF8StringEncoding];
	OAK_ASSERT([text hasPrefix:@"HTTP/1.1 200 "]);
	OAK_ASSERT([text containsString:@"Content-Length: 2\r\n\r\n{}"]);
}

void test_truncate_utf8_keeps_short_text ()
{
	OAK_ASSERT([GeminiTruncateUTF8(@"abc", 10) isEqualToString:@"abc"]);
}

void test_truncate_utf8_respects_limit_and_characters ()
{
	// e-acute is 2 bytes; a family emoji (ZWJ sequence) is 25 bytes.
	NSString* text = @"ab\u00E9\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466cd";
	NSString* cut = GeminiTruncateUTF8(text, 10);
	OAK_ASSERT([cut isEqualToString:@"ab\u00E9"]); // the emoji does not fit and is not split
	OAK_ASSERT([cut lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 10);

	for(NSUInteger limit = 0; limit < 40; ++limit)
		OAK_ASSERT([GeminiTruncateUTF8(text, limit) lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= limit);
}
