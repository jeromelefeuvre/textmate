#import "AgentChatViewController.h"
#import "AgentEditorContext.h"
#import "AgentSession.h"
#import "AgentDiffReview.h"
#import "AcpPermissionSupport.h"
#import "AnthropicSupport.h"
#import "AcpClient.h"

@interface AgentChatViewController () <AgentSessionDelegate, NSTextFieldDelegate>
{
	id <AgentSession> _client;
	AgentEditorContext* _context;
	BOOL _lastWasThought;
	BOOL _lastWasUser;
	BOOL _atLineStart;
	NSAlert* _permissionAlert;
	AgentDiffReview* _permissionReview;
	NSArray<NSDictionary*>* _configOptions;
	NSDictionary* _modes;
	NSDictionary* _models;
	NSArray<NSDictionary*>* _availableSessions;
}
- (void)showPermissionReviews:(NSArray<NSDictionary*>*)reviews index:(NSUInteger)index agentName:(NSString*)agentName options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion;
@property (nonatomic) NSTextView* transcript;
@property (nonatomic) NSTextField* input;
@property (nonatomic) NSButton* sendButton;
@property (nonatomic) NSButton* includeSelection;
@property (nonatomic) NSButton* configurationButton;
@property (nonatomic) NSButton* historyButton;
@property (nonatomic) NSTextField* status;
@end

@implementation AgentChatViewController
- (instancetype)initWithSession:(id <AgentSession>)session context:(AgentEditorContext*)context
{
	if(self = [super initWithNibName:nil bundle:nil])
	{
		_context     = context;
		_atLineStart = YES;
		_client      = session;
		_client.delegate = self;
	}
	return self;
}

- (void)loadView
{
	[self buildContent];
	[self updateStatus];
}

- (void)buildContent
{
	NSScrollView* scrollView = [NSTextView scrollableTextView];
	scrollView.borderType = NSNoBorder;
	self.transcript = scrollView.documentView;
	self.transcript.editable           = NO;
	self.transcript.textContainerInset = NSMakeSize(8, 8);

	self.input = [NSTextField textFieldWithString:@""];
	self.input.placeholderString = @"Ask the agent…";
	self.input.target   = self;
	self.input.action   = @selector(send:);
	self.input.delegate = self;

	self.sendButton = [NSButton buttonWithTitle:@"Send" target:self action:@selector(sendOrStop:)];
	self.includeSelection = [NSButton checkboxWithTitle:@"Include selection" target:nil action:nil];
	self.includeSelection.state = NSControlStateValueOn;
	self.configurationButton = [NSButton buttonWithTitle:@"Settings" target:self action:@selector(showConfigurationMenu:)];
	self.configurationButton.hidden = YES;
	self.historyButton = [NSButton buttonWithTitle:@"History" target:self action:@selector(showSessionHistory:)];
	self.historyButton.hidden = YES;
	self.status = [NSTextField labelWithString:@""];
	self.status.textColor = NSColor.secondaryLabelColor;
	self.status.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	self.status.lineBreakMode = NSLineBreakByTruncatingTail;

	NSStackView* inputRow = [NSStackView stackViewWithViews:@[ self.input, self.sendButton ]];
	NSStackView* footer   = [NSStackView stackViewWithViews:@[ self.configurationButton, self.historyButton, self.includeSelection, self.status ]];
	[self.input setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSStackView* bottom = [NSStackView stackViewWithViews:@[ inputRow, footer ]];
	bottom.orientation = NSUserInterfaceLayoutOrientationVertical;
	bottom.alignment   = NSLayoutAttributeLeading;
	bottom.edgeInsets  = NSEdgeInsetsMake(8, 10, 10, 10);
	[inputRow.widthAnchor constraintEqualToAnchor:bottom.widthAnchor constant:-20].active = YES;

	NSStackView* content = [NSStackView stackViewWithViews:@[ scrollView, bottom ]];
	content.orientation = NSUserInterfaceLayoutOrientationVertical;
	content.spacing     = 0;
	for(NSView* view in @[ scrollView, bottom ])
		[view.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
	[scrollView setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];

	self.view = content;
}

- (BOOL)isBusy
{
	return _client.state == AgentSessionStatePrompting || _client.state == AgentSessionStateStarting;
}

- (void)insertReference:(NSString*)text
{
	[self view]; // loads the controls
	self.includeSelection.state = NSControlStateValueOn;
	NSString* current = self.input.stringValue;
	NSString* separator = current.length && ![current hasSuffix:@" "] ? @" " : @"";
	self.input.stringValue = [NSString stringWithFormat:@"%@%@%@", current, separator, text];
	[self focusInput];
	[self.input.currentEditor moveToEndOfDocument:nil];
}

- (void)focusInput
{
	[self.view.window makeFirstResponder:self.input];
}

- (void)shutdown
{
	[_client stop];
}

// ==============
// = Transcript =
// ==============

- (void)append:(NSString*)text attributes:(NSDictionary*)attributes
{
	if(!text.length)
		return;
	NSTextStorage* storage = self.transcript.textStorage;
	NSScrollView* scrollView = self.transcript.enclosingScrollView;
	BOOL atBottom = NSMaxY(scrollView.contentView.bounds) >= NSHeight(self.transcript.frame) - 20;

	[storage appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attributes]];
	_atLineStart = [text hasSuffix:@"\n"];
	if(atBottom)
		[self.transcript scrollRangeToVisible:NSMakeRange(storage.length, 0)];
}

- (void)appendBlock:(NSString*)text attributes:(NSDictionary*)attributes
{
	if(!_atLineStart)
		[self append:@"\n" attributes:attributes];
	[self append:[text stringByAppendingString:@"\n"] attributes:attributes];
	_lastWasThought = NO;
}

- (NSDictionary*)bodyAttributes   { return @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.systemFontSize], NSForegroundColorAttributeName: NSColor.textColor }; }
- (NSDictionary*)thoughtAttributes { return @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize], NSForegroundColorAttributeName: NSColor.tertiaryLabelColor }; }
- (NSDictionary*)metaAttributes    { return @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightMedium], NSForegroundColorAttributeName: NSColor.secondaryLabelColor }; }
- (NSDictionary*)userAttributes    { return @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold], NSForegroundColorAttributeName: NSColor.controlAccentColor }; }
- (NSDictionary*)errorAttributes   { return @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize], NSForegroundColorAttributeName: NSColor.systemRedColor }; }

// ===========
// = Actions =
// ===========

- (void)sendOrStop:(id)sender
{
	if(_client.state == AgentSessionStatePrompting)
		[_client cancelTurn];
	else
		[self send:sender];
}

- (void)send:(id)sender
{
	NSString* text = [self.input.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	if(!text.length || _client.state == AgentSessionStatePrompting || _client.state == AgentSessionStateStarting)
		return;

	self.input.stringValue = @"";
	[self appendBlock:[@"\n" stringByAppendingString:text] attributes:[self userAttributes]];
	[_client sendPrompt:text includeSelection:self.includeSelection.state == NSControlStateValueOn];
}

- (void)updateStatus
{
	BOOL busy = _client.state == AgentSessionStatePrompting;
	self.sendButton.title   = busy ? @"Stop" : @"Send";
	self.sendButton.enabled = _client.state != AgentSessionStateStarting;
	self.input.enabled      = !busy && _client.state != AgentSessionStateStarting;

	switch(_client.state)
	{
		case AgentSessionStateIdle:      self.status.stringValue = @"Not started"; break;
		case AgentSessionStateStarting:  self.status.stringValue = @"Starting agent…"; break;
		case AgentSessionStateReady:     self.status.stringValue = [NSString stringWithFormat:@"%@ ready", _client.agentName]; break;
		case AgentSessionStatePrompting: self.status.stringValue = [NSString stringWithFormat:@"%@ is working…", _client.agentName]; break;
	}
	NSResponder* responder = self.view.window.firstResponder;
	BOOL focusInPane = [responder isKindOfClass:[NSView class]] && [(NSView*)responder isDescendantOf:self.view];
	if(self.input.enabled && focusInPane && responder != self.input.currentEditor)
		[self.view.window makeFirstResponder:self.input];
}

// ======================
// = AgentSessionDelegate  =
// ======================

- (void)agentSession:(id <AgentSession>)session didChangeState:(AgentSessionState)state
{
	// A permission sheet left over from a turn that ended or was cancelled
	// has already been answered with "cancelled".
	if(state != AgentSessionStatePrompting && _permissionAlert)
		[self.view.window endSheet:_permissionAlert.window returnCode:NSModalResponseCancel];
	if(state != AgentSessionStatePrompting && _permissionReview)
		[_permissionReview dismiss];
	[self updateStatus];
}

- (void)agentSession:(id <AgentSession>)session didReceiveText:(NSString*)text isThought:(BOOL)isThought
{
	if(_lastWasUser && !_atLineStart)
		[self append:@"\n" attributes:[self bodyAttributes]];
	_lastWasUser = NO;
	if(isThought != _lastWasThought && !_atLineStart)
		[self append:@"\n" attributes:[self bodyAttributes]];
	_lastWasThought = isThought;
	[self append:text attributes:isThought ? [self thoughtAttributes] : [self bodyAttributes]];
}

- (void)agentSession:(id <AgentSession>)session didReceiveUserText:(NSString*)text isFirstChunk:(BOOL)isFirstChunk
{
	if(isFirstChunk)
		[self appendBlock:@"You:" attributes:[self userAttributes]];
	[self append:text attributes:[self userAttributes]];
	_lastWasUser = YES;
}

- (void)agentSession:(id <AgentSession>)session didStartToolCall:(NSString*)title kind:(NSString*)kind
{
	[self appendBlock:[NSString stringWithFormat:@"▸ %@", title] attributes:[self metaAttributes]];
}

- (void)agentSession:(id <AgentSession>)session toolCall:(NSString*)title didFinishWithStatus:(NSString*)status
{
	if([status isEqualToString:@"failed"])
		[self appendBlock:[NSString stringWithFormat:@"✗ %@ failed", title] attributes:[self errorAttributes]];
}

- (void)agentSession:(id <AgentSession>)session didUpdatePlan:(NSArray<NSDictionary*>*)entries
{
	NSMutableArray* lines = [NSMutableArray arrayWithObject:@"Plan:"];
	for(NSDictionary* entry in entries)
	{
		NSString* status = entry[@"status"];
		NSString* mark = [status isEqualToString:@"completed"] ? @"☑" : ([status isEqualToString:@"in_progress"] ? @"◐" : @"☐");
		[lines addObject:[NSString stringWithFormat:@"  %@ %@", mark, entry[@"content"] ?: @""]];
	}
	[self appendBlock:[lines componentsJoinedByString:@"\n"] attributes:[self metaAttributes]];
}

- (void)agentSession:(id <AgentSession>)session didFinishTurnWithStopReason:(NSString*)stopReason
{
	if(![stopReason isEqualToString:@"end_turn"])
		[self appendBlock:[NSString stringWithFormat:@"(turn ended: %@)", [stopReason stringByReplacingOccurrencesOfString:@"_" withString:@" "]] attributes:[self metaAttributes]];
	[self requestAttention:@"Finished"];
}

- (void)agentSession:(id <AgentSession>)session didFailWithMessage:(NSString*)message
{
	[self appendBlock:message attributes:[self errorAttributes]];
	[self requestAttention:message];
}

- (void)requestAttention:(NSString*)message
{
	if(self.attentionHandler)
		self.attentionHandler(message);
}

- (void)agentSession:(id <AgentSession>)session didUpdateConfiguration:(NSArray<NSDictionary*>*)configOptions modes:(NSDictionary*)modes models:(NSDictionary*)models
{
	_configOptions = configOptions ?: @[ ];
	_modes = modes;
	_models = models;
	self.configurationButton.hidden = _configOptions.count == 0 && ![_modes[@"availableModes"] isKindOfClass:[NSArray class]] && ![_models[@"availableModels"] isKindOfClass:[NSArray class]];
}

- (void)agentSession:(id <AgentSession>)session didUpdateAvailableSessions:(NSArray<NSDictionary*>*)sessions
{
	NSMutableArray* previousSessions = [NSMutableArray array];
	NSString* currentSessionId = [(AcpClient*)_client currentSessionId];
	for(NSDictionary* candidate in sessions)
		if([candidate isKindOfClass:[NSDictionary class]] && [candidate[@"sessionId"] isKindOfClass:[NSString class]] && ![candidate[@"sessionId"] isEqual:currentSessionId])
			[previousSessions addObject:candidate];
	_availableSessions = previousSessions;
	self.historyButton.hidden = _availableSessions.count == 0;
}

- (void)showSessionHistory:(NSButton*)sender
{
	NSMenu* menu = [NSMenu new];
	for(NSDictionary* session in _availableSessions)
	{
		NSString* sessionId = session[@"sessionId"];
		if(![sessionId isKindOfClass:[NSString class]] || [sessionId isEqual:((AcpClient*)_client).currentSessionId]) continue;
		NSString* title = [session[@"title"] isKindOfClass:[NSString class]] ? session[@"title"] : [sessionId substringToIndex:MIN(sessionId.length, 16)];
		NSMenuItem* item = [menu addItemWithTitle:title action:@selector(resumeSessionFromMenu:) keyEquivalent:@""];
		item.target = self;
		item.representedObject = session;
		item.toolTip = sessionId;
	}
	if(menu.numberOfItems)
		[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds)) inView:sender];
}

- (void)resumeSessionFromMenu:(NSMenuItem*)sender
{
	NSDictionary* session = sender.representedObject;
	[self.transcript.textStorage setAttributedString:[NSAttributedString new]];
	_atLineStart = YES;
	_lastWasUser = NO;
	_lastWasThought = NO;
	NSString* title = [session[@"title"] isKindOfClass:[NSString class]] ? session[@"title"] : @"Previous session";
	[self appendBlock:[NSString stringWithFormat:@"Resuming: %@", title] attributes:[self metaAttributes]];
	if([_client respondsToSelector:@selector(resumeSession:)])
		[(AcpClient*)_client resumeSession:session];
}

- (NSArray<NSDictionary*>*)flattenedOptions:(NSArray*)options
{
	NSMutableArray* result = [NSMutableArray array];
	for(NSDictionary* value in options)
	{
		if([value[@"options"] isKindOfClass:[NSArray class]])
			[result addObjectsFromArray:value[@"options"]];
		else
			[result addObject:value];
	}
	return result;
}

- (void)addConfigurationMenuForState:(NSDictionary*)state valuesKey:(NSString*)valuesKey identifierKey:(NSString*)identifierKey currentKey:(NSString*)currentKey kind:(NSString*)kind label:(NSString*)label menu:(NSMenu*)menu
{
	NSArray* values = state[valuesKey];
	if(![values isKindOfClass:[NSArray class]] || !values.count) return;
	NSString* current = state[currentKey];
	NSString* currentName = current;
	for(NSDictionary* value in values)
		if([value[identifierKey] isEqual:current]) currentName = value[@"name"] ?: current;
	NSMenuItem* parent = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@: %@", label, currentName ?: @""] action:nil keyEquivalent:@""];
	NSMenu* submenu = [NSMenu new];
	for(NSDictionary* value in values)
	{
		NSString* valueId = value[identifierKey], *name = value[@"name"];
		if(![valueId isKindOfClass:[NSString class]] || ![name isKindOfClass:[NSString class]]) continue;
		NSMenuItem* item = [submenu addItemWithTitle:name action:@selector(selectConfigurationValue:) keyEquivalent:@""];
		item.target = self;
		item.representedObject = @{ @"kind": kind, @"id": valueId };
		item.toolTip = value[@"description"];
		item.state = [valueId isEqual:current] ? NSControlStateValueOn : NSControlStateValueOff;
	}
	parent.submenu = submenu;
	[menu addItem:parent];
}

- (void)showConfigurationMenu:(NSButton*)sender
{
	NSMenu* menu = [NSMenu new];
	NSMutableSet* categories = [NSMutableSet set];
	for(NSDictionary* option in _configOptions)
	{
		if(![option[@"type"] isEqual:@"select"] || ![option[@"options"] isKindOfClass:[NSArray class]]) continue;
		NSString* identifier = option[@"id"];
		if(![identifier isKindOfClass:[NSString class]]) continue;
		NSString* category = option[@"category"] ?: identifier;
		[categories addObject:category];
		NSArray* values = [self flattenedOptions:option[@"options"]];
		NSString* current = option[@"currentValue"], *currentName = current;
		for(NSDictionary* value in values)
			if([value[@"value"] isEqual:current]) currentName = value[@"name"] ?: current;
		NSMenuItem* parent = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%@: %@", option[@"name"] ?: identifier, currentName ?: @""] action:nil keyEquivalent:@""];
		NSMenu* submenu = [NSMenu new];
		for(NSDictionary* value in values)
		{
			NSString* valueId = value[@"value"], *name = value[@"name"];
			if(![valueId isKindOfClass:[NSString class]] || ![name isKindOfClass:[NSString class]]) continue;
			NSMenuItem* item = [submenu addItemWithTitle:name action:@selector(selectConfigurationValue:) keyEquivalent:@""];
			item.target = self;
			item.representedObject = @{ @"kind": @"config", @"id": identifier, @"value": valueId };
			item.toolTip = value[@"description"];
			item.state = [valueId isEqual:current] ? NSControlStateValueOn : NSControlStateValueOff;
		}
		parent.submenu = submenu;
		[menu addItem:parent];
	}
	if(![categories containsObject:@"mode"])
		[self addConfigurationMenuForState:_modes valuesKey:@"availableModes" identifierKey:@"id" currentKey:@"currentModeId" kind:@"mode" label:@"Mode" menu:menu];
	if(![categories containsObject:@"model"])
		[self addConfigurationMenuForState:_models valuesKey:@"availableModels" identifierKey:@"modelId" currentKey:@"currentModelId" kind:@"model" label:@"Model" menu:menu];
	if(menu.numberOfItems)
		[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds)) inView:sender];
}

- (void)selectConfigurationValue:(NSMenuItem*)sender
{
	NSDictionary* selection = sender.representedObject;
	NSString* kind = selection[@"kind"], *identifier = selection[@"id"];
	if([kind isEqual:@"config"] && [_client respondsToSelector:@selector(setConfigOption:value:)])
		[(AcpClient*)_client setConfigOption:identifier value:selection[@"value"]];
	else if([kind isEqual:@"mode"] && [_client respondsToSelector:@selector(setLegacyMode:)])
		[(AcpClient*)_client setLegacyMode:identifier];
	else if([kind isEqual:@"model"] && [_client respondsToSelector:@selector(setLegacyModel:)])
		[(AcpClient*)_client setLegacyModel:identifier];
}

- (void)agentSession:(id <AgentSession>)session requestPermissionFor:(NSString*)title options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion
{
	NSAlert* alert = [NSAlert new];
	alert.messageText     = [NSString stringWithFormat:@"%@ wants to:", session.agentName];
	alert.informativeText = title;

	// NSAlert keeps buttons in order; allow options first so Return allows
	// once, and Escape maps to the last button we add (cancel).
	NSArray* sorted = [options sortedArrayUsingComparator:^NSComparisonResult(NSDictionary* lhs, NSDictionary* rhs){
		NSArray* order = @[ @"allow_once", @"allow_always", @"reject_once", @"reject_always" ];
		NSUInteger l = [order indexOfObject:lhs[@"kind"]], r = [order indexOfObject:rhs[@"kind"]];
		return l < r ? NSOrderedAscending : (l > r ? NSOrderedDescending : NSOrderedSame);
	}];
	for(NSDictionary* option in sorted)
		[alert addButtonWithTitle:option[@"name"] ?: option[@"optionId"]];
	NSButton* cancel = [alert addButtonWithTitle:@"Cancel"];
	cancel.keyEquivalent = @"\e";

	_permissionAlert = alert;
	[self requestAttention:@"Waiting for permission"];
	[alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response){
		if(_permissionAlert == alert)
			_permissionAlert = nil;
		NSInteger index = response - NSAlertFirstButtonReturn;
		completion(index >= 0 && index < (NSInteger)sorted.count ? sorted[index][@"optionId"] : nil);
	}];
}

- (void)agentSession:(id <AgentSession>)session requestPermissionForToolCall:(NSDictionary*)toolCall title:(NSString*)title options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion
{
	NSArray<NSDictionary*>* diffs = AcpPermissionDiffs(toolCall);
	if(!diffs.count)
		return [self agentSession:session requestPermissionFor:title options:options completion:completion];

	// Validate every file before showing any review so we never approve only
	// part of a multi-file operation when one diff cannot be reconstructed.
	NSMutableArray<NSDictionary*>* reviews = [NSMutableArray arrayWithCapacity:diffs.count];
	NSMutableSet<NSString*>* paths = [NSMutableSet set];
	NSMutableArray<NSString*>* outsidePaths = [NSMutableArray array];
	for(NSDictionary* diff in diffs)
	{
		NSString* requested = [diff[@"path"] isKindOfClass:[NSString class]] ? diff[@"path"] : nil;
		NSString* path = requested ? [_context workspacePathForPath:requested] : nil;
		if(requested.length && !path)
		{
			// Outside the project (or a link leaving it): still reviewed as a
			// diff, after an explicit warning.
			NSString* base = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
			path = (requested.isAbsolutePath ? requested : [base stringByAppendingPathComponent:requested]).stringByStandardizingPath;
			[outsidePaths addObject:path];
		}
		if(!path || [paths containsObject:path])
			return [self agentSession:session requestPermissionFor:title options:options completion:completion];
		[paths addObject:path];

		BOOL exists = [NSFileManager.defaultManager fileExistsAtPath:path];
		NSString* original = exists ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : @"";
		NSString* error = nil;
		NSString* proposed = original ? AcpPermissionProposedContents(original, diff, &error) : nil;
		if(!proposed)
			return [self agentSession:session requestPermissionFor:title options:options completion:completion];
		[reviews addObject:@{ @"path": path, @"original": original, @"proposed": proposed }];
	}

	if(!outsidePaths.count)
		return [self showPermissionReviews:reviews index:0 agentName:session.agentName options:options completion:completion];

	NSMutableArray* shown = [NSMutableArray array];
	for(NSString* path in outsidePaths)
		[shown addObject:path.stringByAbbreviatingWithTildeInPath];

	NSAlert* alert = [NSAlert new];
	alert.alertStyle      = NSAlertStyleWarning;
	alert.messageText     = [NSString stringWithFormat:@"%@ wants to edit %@ outside this project", session.agentName, outsidePaths.count == 1 ? @"a file" : @"files"];
	alert.informativeText = [NSString stringWithFormat:@"%@\n\nReview this change only if you intended to edit a file in another place.", [shown componentsJoinedByString:@"\n"]];
	[alert addButtonWithTitle:@"Review Change"];
	NSButton* cancel = [alert addButtonWithTitle:@"Reject"];
	cancel.keyEquivalent = @"\e";

	NSString* agentName = session.agentName;
	__weak AgentChatViewController* weakSelf = self;
	_permissionAlert = alert;
	[self requestAttention:@"Waiting for permission"];
	[alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response){
		AgentChatViewController* strongSelf = weakSelf;
		if(strongSelf && strongSelf->_permissionAlert == alert)
			strongSelf->_permissionAlert = nil;
		if(response == NSAlertFirstButtonReturn && strongSelf)
			[strongSelf showPermissionReviews:reviews index:0 agentName:agentName options:options completion:completion];
		else if(response == NSAlertSecondButtonReturn)
			completion(AcpPermissionOptionForOutcome(options, NO));
		else
			completion(nil); // the sheet was ended because the turn stopped
	}];
}

- (void)showPermissionReviews:(NSArray<NSDictionary*>*)reviews index:(NSUInteger)index agentName:(NSString*)agentName options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion
{
	if(index == 0)
		[self requestAttention:@"Waiting for permission"];
	NSDictionary* entry = reviews[index];
	_permissionReview = [[AgentDiffReview alloc] initWithPath:entry[@"path"] originalContents:entry[@"original"] proposedContents:entry[@"proposed"] title:agentName context:_context];
	__weak AgentDiffReview* weakReview = _permissionReview;
	__weak AgentChatViewController* weakSelf = self;
	_permissionReview.completion = ^(AgentDiffReviewOutcome outcome){
		AgentDiffReview* review = weakReview;
		AgentChatViewController* strongSelf = weakSelf;
		if(strongSelf && strongSelf->_permissionReview == review) strongSelf->_permissionReview = nil;
		if(outcome == AgentDiffReviewAccepted && index + 1 < reviews.count)
		{
			if(strongSelf)
				return [strongSelf showPermissionReviews:reviews index:index + 1 agentName:agentName options:options completion:completion];
			return completion(nil);
		}
		completion(outcome == AgentDiffReviewAccepted ? AcpPermissionOptionForOutcome(options, YES) : (outcome == AgentDiffReviewRejected ? AcpPermissionOptionForOutcome(options, NO) : nil));
	};
	[_permissionReview show];
}

- (void)agentSessionDidCancelPendingPermission:(id <AgentSession>)session
{
	[_permissionReview dismiss];
	_permissionReview = nil;
	if(_permissionAlert)
		[self.view.window endSheet:_permissionAlert.window returnCode:NSModalResponseCancel];
}
@end
