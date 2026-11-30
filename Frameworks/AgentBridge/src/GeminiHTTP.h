// Minimal HTTP/1.1 request parsing for GeminiIDEServer, kept apart so it can
// be unit tested. Only what Gemini CLI's MCP client sends: a request line,
// headers, and a Content-Length body (no chunked uploads).

@interface GeminiHTTPRequest : NSObject
@property (nonatomic, readonly) NSString* method;
@property (nonatomic, readonly) NSString* path;    // without the query string
@property (nonatomic, readonly) NSDictionary<NSString*, NSString*>* headers; // names lowercased
@property (nonatomic, readonly) NSData* body;
@end

typedef NS_ENUM(NSInteger, GeminiHTTPParseResult) {
	GeminiHTTPParseIncomplete, // wait for more bytes
	GeminiHTTPParseComplete,   // *request is set and its bytes were removed from the buffer
	GeminiHTTPParseInvalid,    // close the connection
};

// Parses one request from the front of buffer.
GeminiHTTPParseResult GeminiHTTPParseRequest (NSMutableData* buffer, GeminiHTTPRequest** request);

// A complete response with Content-Length.
NSData* GeminiHTTPResponse (NSInteger status, NSDictionary<NSString*, NSString*>* headers, NSData* body);

// The longest prefix of text, ending on a whole character (composed
// sequences such as emoji with modifiers are kept together), whose UTF-8
// encoding fits in maxBytes.
NSString* GeminiTruncateUTF8 (NSString* text, NSUInteger maxBytes);
