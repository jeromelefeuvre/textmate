// Protocol helpers for AnthropicAgent that do not touch the network or the
// UI, kept apart so they can be unit tested.

// Splits a Server-Sent Events byte stream into the JSON objects carried by
// its data: fields. Feed bytes as they arrive; events split across chunks
// are reassembled.
@interface AnthropicEventStream : NSObject
@property (nonatomic, copy) void(^eventHandler)(NSDictionary* event);
@property (nonatomic, copy) void(^malformedHandler)(NSString* data); // data: payload that is not a JSON object
- (void)appendData:(NSData*)data;
@end

// The assistant content to send back in later requests. After a server-side
// fallback, thinking, redacted_thinking, tool_use and any unrecognized blocks
// that come before the last fallback block belong to the declined attempt
// and must be left out; the fallback block itself stays where it is.
NSArray<NSDictionary*>* AnthropicContentForHistory (NSArray<NSDictionary*>* content);

// Replaces oldString with newString in contents. Without replaceAll the match
// must be unique. Returns nil and sets *errorMessage otherwise.
NSString* AnthropicApplyEdit (NSString* contents, NSString* oldString, NSString* newString, BOOL replaceAll, NSString** errorMessage);
