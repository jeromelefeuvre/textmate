#import "AgentEditorContext.h"
#import <DocumentWindow/DocumentWindowController.h>
#import <OakTextView/OakTextView.h>
#import <document/OakDocument.h>
#import <document/OakDocumentController.h>
#import <ns/ns.h>
#include <text/types.h>

static void* kKVOContext = &kKVOContext;
static NSTimeInterval const kSelectionCoalesceDelay = 0.05;

// TextMate positions are (line, UTF-8 byte column); resolve one to a buffer
// offset and a UTF-16 column.
namespace
{
	struct resolved_pos_t { size_t offset, line, character; };

	resolved_pos_t resolve (std::string const& buf, text::pos_t const& pos)
	{
		size_t lineBegin = 0;
		for(size_t line = 0; line < pos.line; ++line)
		{
			size_t eol = buf.find('\n', lineBegin);
			if(eol == std::string::npos)
				break;
			lineBegin = eol + 1;
		}
		size_t lineEnd = buf.find('\n', lineBegin);
		size_t offset  = std::min(lineBegin + pos.column, lineEnd == std::string::npos ? buf.size() : lineEnd);
		return { offset, pos.line, to_ns(buf.substr(lineBegin, offset - lineBegin)).length };
	}
}

@interface AgentSelection ()
@property (nonatomic, readwrite) NSString* path;
@property (nonatomic, readwrite) NSString* text;
@property (nonatomic, readwrite) NSUInteger startLine;
@property (nonatomic, readwrite) NSUInteger startCharacter;
@property (nonatomic, readwrite) NSUInteger endLine;
@property (nonatomic, readwrite) NSUInteger endCharacter;
@property (nonatomic, readwrite, getter = isEmpty) BOOL empty;
@end

@implementation AgentSelection
@end

@interface AgentEditorContext ()
{
	NSHashTable<id <AgentEditorContextObserver>>* _observers;
	AgentSelection* _cachedSelection;
	BOOL _selectionIsStale;
	DocumentWindowController* _observed; // strong until -invalidate so KVO can always be removed
}
@property (nonatomic, readwrite, weak) DocumentWindowController* windowController;
@property (nonatomic, readwrite) NSArray<NSString*>* workspaceFolders;
@end

@implementation AgentEditorContext
- (instancetype)initWithWindowController:(DocumentWindowController*)controller
{
	if(self = [super init])
	{
		_windowController = controller;
		_observers        = [NSHashTable weakObjectsHashTable];
		_selectionIsStale = YES;
		_workspaceFolders = [self computeWorkspaceFolders];

		for(NSString* keyPath in @[ @"projectPath", @"selectedDocument", @"textView.selectionString" ])
			[controller addObserver:self forKeyPath:keyPath options:0 context:kKVOContext];
		_observed = controller;
	}
	return self;
}

- (void)dealloc
{
	[self invalidate];
}

- (void)invalidate
{
	[NSObject cancelPreviousPerformRequestsWithTarget:self];
	if(_observed)
	{
		for(NSString* keyPath in @[ @"projectPath", @"selectedDocument", @"textView.selectionString" ])
			[_observed removeObserver:self forKeyPath:keyPath context:kKVOContext];
		_observed = nil;
	}
}

- (NSWindow*)window
{
	return _windowController.window;
}

- (void)addObserver:(id <AgentEditorContextObserver>)observer    { [_observers addObject:observer]; }
- (void)removeObserver:(id <AgentEditorContextObserver>)observer { [_observers removeObject:observer]; }

// ========
// = KVO  =
// ========

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(id)object change:(NSDictionary*)change context:(void*)context
{
	if(context != kKVOContext)
		return [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];

	if([keyPath isEqualToString:@"projectPath"])
	{
		NSArray* folders = [self computeWorkspaceFolders];
		if(![folders isEqualToArray:_workspaceFolders])
		{
			self.workspaceFolders = folders;
			for(id <AgentEditorContextObserver> observer in _observers.allObjects)
			{
				if([observer respondsToSelector:@selector(editorContextDidChangeWorkspaceFolders:)])
					[observer editorContextDidChangeWorkspaceFolders:self];
			}
		}
	}

	// A KVO change fires on every keystroke and caret move: coalesce, and only
	// compute the selection when someone asks for it.
	_selectionIsStale = YES;
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(notifySelectionChange) object:nil];
	[self performSelector:@selector(notifySelectionChange) withObject:nil afterDelay:kSelectionCoalesceDelay];
}

- (void)notifySelectionChange
{
	for(id <AgentEditorContextObserver> observer in _observers.allObjects)
	{
		if([observer respondsToSelector:@selector(editorContextDidChangeSelection:)])
			[observer editorContextDidChangeSelection:self];
	}
}

- (NSArray<NSString*>*)computeWorkspaceFolders
{
	NSString* projectPath = _windowController.projectPath;
	return projectPath ? @[ projectPath ] : @[ ];
}

// =============
// = Selection =
// =============

- (AgentSelection*)currentSelection
{
	if(!_selectionIsStale)
		return _cachedSelection;

	_selectionIsStale = NO;
	_cachedSelection  = nil;

	OakDocument* document = _windowController.selectedDocument;
	OakTextView* textView = _windowController.textView;
	if(!document.path || !textView)
		return nil;

	text::selection_t sel(to_s(textView.selectionString ?: @"1"));
	text::range_t range = sel.empty() ? text::range_t() : sel.begin()->normalized();

	std::string const buf = to_s(document.content ?: @"");
	resolved_pos_t from = resolve(buf, range.min()), to = resolve(buf, range.max());

	AgentSelection* res = [AgentSelection new];
	res.path           = document.path;
	res.text           = to_ns(buf.substr(from.offset, to.offset - from.offset)) ?: @"";
	res.startLine      = from.line;
	res.startCharacter = from.character;
	res.endLine        = to.line;
	res.endCharacter   = to.character;
	res.empty          = from.offset == to.offset;
	return _cachedSelection = res;
}

// ===========
// = Buffers =
// ===========

- (OakDocument*)openDocumentAtPath:(NSString*)path
{
	NSString* wanted = path.stringByStandardizingPath;
	for(OakDocument* document in OakDocumentController.sharedInstance.openDocuments)
	{
		if(document.isLoaded && [document.path.stringByStandardizingPath isEqualToString:wanted])
			return document;
	}
	return nil;
}

- (NSString*)contentsOfFileAtPath:(NSString*)path
{
	if(OakDocument* document = [self openDocumentAtPath:path])
		return document.content;
	return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

- (BOOL)hasUnsavedChangesAtPath:(NSString*)path
{
	return [self openDocumentAtPath:path].isDocumentEdited;
}

static BOOL IsInsideFolder (NSString* path, NSString* folder)
{
	return [path isEqualToString:folder] || [path hasPrefix:[folder hasSuffix:@"/"] ? folder : [folder stringByAppendingString:@"/"]];
}

- (NSString*)workspacePathForPath:(NSString*)path
{
	NSArray<NSString*>* folders = self.workspaceFolders;
	if(![path isKindOfClass:[NSString class]] || !path.length || !folders.count)
		return nil;
	if(!path.isAbsolutePath)
		path = [folders.firstObject stringByAppendingPathComponent:path];

	NSString* standardized = path.stringByStandardizingPath;
	NSString* resolved     = standardized.stringByResolvingSymlinksInPath;
	for(NSString* folder in folders)
	{
		if(IsInsideFolder(standardized, folder.stringByStandardizingPath) && IsInsideFolder(resolved, folder.stringByStandardizingPath.stringByResolvingSymlinksInPath))
			return standardized;
	}
	return nil;
}
@end

BOOL AgentWriteFile (NSString* path, NSString* contents, NSError** error)
{
	NSFileManager* fm = NSFileManager.defaultManager;
	NSString* target = path.stringByResolvingSymlinksInPath; // the link's target, when path is a link
	NSDictionary* attributes = [fm attributesOfItemAtPath:target error:nil];

	[fm createDirectoryAtPath:target.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
	if(![contents writeToFile:target atomically:YES encoding:NSUTF8StringEncoding error:error])
		return NO;

	if(NSNumber* permissions = attributes[NSFilePosixPermissions])
		[fm setAttributes:@{ NSFilePosixPermissions: permissions } ofItemAtPath:target error:nil];
	return YES;
}

NSString* AgentMentionText (NSString* path, NSArray<NSString*>* workspaceFolders, NSInteger startLine, NSInteger endLine, NSInteger endCharacter)
{
	NSString* shown = path;
	for(NSString* folder in workspaceFolders)
	{
		NSString* root = [folder.stringByStandardizingPath stringByAppendingString:@"/"];
		if([path.stringByStandardizingPath hasPrefix:root])
		{
			shown = [path.stringByStandardizingPath substringFromIndex:root.length];
			break;
		}
	}

	if(startLine < 0)
		return [@"@" stringByAppendingString:shown];
	if(endLine > startLine && endCharacter == 0)
		--endLine;
	if(endLine <= startLine)
		return [NSString stringWithFormat:@"@%@#L%ld", shown, startLine + 1];
	return [NSString stringWithFormat:@"@%@#L%ld-%ld", shown, startLine + 1, endLine + 1];
}
