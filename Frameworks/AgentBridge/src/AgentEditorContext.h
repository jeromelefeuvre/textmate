// Editor side of the agent integration, independent of any agent protocol.
//
// One context per project window. It tracks the window's project folder and
// the selection in its text view (through KVO, coalesced), and gives
// transports access to buffer contents that may not be saved yet.

@class DocumentWindowController;
@class AgentEditorContext;

// Positions follow the LSP/VS Code convention: zero-based lines, columns in
// UTF-16 code units.
@interface AgentSelection : NSObject
@property (nonatomic, readonly) NSString* path;
@property (nonatomic, readonly) NSString* text;
@property (nonatomic, readonly) NSUInteger startLine;
@property (nonatomic, readonly) NSUInteger startCharacter;
@property (nonatomic, readonly) NSUInteger endLine;
@property (nonatomic, readonly) NSUInteger endCharacter;
@property (nonatomic, readonly, getter = isEmpty) BOOL empty;
@end

@protocol AgentEditorContextObserver <NSObject>
@optional
- (void)editorContextDidChangeSelection:(AgentEditorContext*)context;
- (void)editorContextDidChangeWorkspaceFolders:(AgentEditorContext*)context;
@end

@interface AgentEditorContext : NSObject
- (instancetype)initWithWindowController:(DocumentWindowController*)controller;
- (void)invalidate; // stops observing; call before the window controller goes away

@property (nonatomic, readonly, weak) DocumentWindowController* windowController;
@property (nonatomic, readonly) NSWindow* window;
@property (nonatomic, readonly) NSArray<NSString*>* workspaceFolders;
@property (nonatomic, readonly) AgentSelection* currentSelection; // nil when the selected document has no path

- (void)addObserver:(id <AgentEditorContextObserver>)observer;
- (void)removeObserver:(id <AgentEditorContextObserver>)observer;

// Buffer contents when the file is open in TextMate (unsaved edits included),
// otherwise the file on disk. Returns nil when neither is readable.
- (NSString*)contentsOfFileAtPath:(NSString*)path;
// YES when the file is open in TextMate with unsaved changes.
- (BOOL)hasUnsavedChangesAtPath:(NSString*)path;

// Absolute, standardized form of path when it lies inside one of the
// workspace folders (symbolic links included), nil otherwise. Relative paths
// are taken relative to the first workspace folder. Agents only get to read
// and write what this accepts.
- (NSString*)workspacePathForPath:(NSString*)path;
@end

// Writes an agent's accepted edit. A symbolic link is followed so its target
// changes and the link stays; an existing file keeps its permissions. The
// write is atomic and creates missing parent directories.
BOOL AgentWriteFile (NSString* path, NSString* contents, NSError** error);

// "@path#L5-10" for a mention typed into an agent's prompt, the form Claude
// Code uses for its own at-mentions. path is made relative to the first
// workspace folder containing it. Lines are zero-based; startLine < 0 means
// the whole file. A selection ending at column 0 of a line does not count
// that line.
NSString* AgentMentionText (NSString* path, NSArray<NSString*>* workspaceFolders, NSInteger startLine, NSInteger endLine, NSInteger endCharacter);
