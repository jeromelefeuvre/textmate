#import "AgentKeychain.h"
#import <Security/Security.h>

static NSString* const kService = @"TextMate Anthropic API Key";
static NSString* const kAccount = @"default";

static NSDictionary* BaseQuery ()
{
	return @{
		(__bridge id)kSecClass:       (__bridge id)kSecClassGenericPassword,
		(__bridge id)kSecAttrService: kService,
		(__bridge id)kSecAttrAccount: kAccount,
	};
}

NSString* AgentKeychainAnthropicAPIKey ()
{
	NSMutableDictionary* query = [BaseQuery() mutableCopy];
	query[(__bridge id)kSecReturnData] = @YES;
	query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;

	CFTypeRef result = NULL;
	if(SecItemCopyMatching((__bridge CFDictionaryRef)query, &result) != errSecSuccess || !result)
		return nil;
	NSData* data = CFBridgingRelease(result);
	NSString* apiKey = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
	return apiKey.length ? apiKey : nil;
}

BOOL AgentKeychainSetAnthropicAPIKey (NSString* apiKey)
{
	apiKey = [apiKey stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	if(!apiKey.length)
	{
		OSStatus status = SecItemDelete((__bridge CFDictionaryRef)BaseQuery());
		return status == errSecSuccess || status == errSecItemNotFound;
	}

	NSData* data = [apiKey dataUsingEncoding:NSUTF8StringEncoding];
	OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)BaseQuery(), (__bridge CFDictionaryRef)@{ (__bridge id)kSecValueData: data });
	if(status == errSecItemNotFound)
	{
		NSMutableDictionary* item = [BaseQuery() mutableCopy];
		item[(__bridge id)kSecValueData] = data;
		item[(__bridge id)kSecAttrLabel] = kService;
		status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
	}
	if(status != errSecSuccess)
		os_log_error(OS_LOG_DEFAULT, "Storing the Anthropic API key in the keychain failed: %d", (int)status);
	return status == errSecSuccess;
}
