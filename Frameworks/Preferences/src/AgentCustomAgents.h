// Agents the user adds in Settings → Agents: a name, a command run in the
// project folder through the login shell, and how the agent pane shows it.
//
// Stored as an array of dictionaries under kUserDefaultsCustomAgentsKey:
// "identifier" (stable, names the agent of a restored tab), "name",
// "command" and "kind" ("acp" or "terminal"). The single ACP command of
// earlier versions (kUserDefaultsAgentCommandKey) becomes the first entry,
// keeping its "acp" identifier.

extern NSString* const AgentCustomAgentKindACP;      // a chat, the agent speaking ACP over stdio
extern NSString* const AgentCustomAgentKindTerminal; // its own interface in the embedded terminal

NSArray<NSDictionary*>* AgentCustomAgents ();
void AgentSetCustomAgents (NSArray<NSDictionary*>* agents);
NSDictionary* AgentNewCustomAgent (); // an empty ACP entry with a fresh identifier
// A name for an agent without one: its program, past npx and options
// ("npx -y @scope/some-acp" gives "some-acp").
NSString* AgentCustomAgentDefaultName (NSString* command);
