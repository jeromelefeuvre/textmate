// The Anthropic API key used by the built-in Claude chat, kept in the login
// keychain rather than in the defaults database.

NSString* AgentKeychainAnthropicAPIKey ();                // nil when none is stored
BOOL AgentKeychainSetAnthropicAPIKey (NSString* apiKey); // nil or empty removes it
