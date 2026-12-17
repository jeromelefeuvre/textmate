// Previous Claude Code sessions of a project, read from Claude Code's own
// transcripts: <claude dir>/projects/<project folder, every character other
// than a letter or a digit turned into "-">/<session id>.jsonl.
//
// The format is Claude Code's and undocumented. The title is the session's
// custom title (/rename), else the title Claude generated, else the first
// thing the user wrote; a file that cannot be read is skipped.

@interface AgentPreviousSession : NSObject
@property (nonatomic, readonly) NSString* identifier; // for claude --resume
@property (nonatomic, readonly) NSString* title;
@property (nonatomic, readonly) NSDate* date;         // last change
@end

// <claude dir>: $CLAUDE_CONFIG_DIR, else ~/.claude.
NSString* AgentClaudeDirectory ();
NSString* AgentClaudeProjectFolderName (NSString* projectPath);

// Claude Code's session ids are UUIDs; anything else (a file name or a
// saved value with shell characters) is not one.
BOOL AgentIsClaudeSessionIdentifier (NSString* identifier);

// Whether Claude Code has a transcript for that session of the project.
BOOL AgentClaudeCodeSessionExists (NSString* projectPath, NSString* claudeDirectory, NSString* identifier);

// A tab title from the first thing the user asked: one line, cut on a word
// before about 28 characters.
NSString* AgentTabTitleForPrompt (NSString* prompt);

// Most recent first, at most limit.
NSArray<AgentPreviousSession*>* AgentClaudeCodeSessions (NSString* projectPath, NSString* claudeDirectory, NSUInteger limit);
