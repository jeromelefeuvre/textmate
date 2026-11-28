#import "AgentChatWindowController.h"
#import "AgentEditorContext.h"
#import "AgentSession.h"

@interface AgentChatWindowController () <AgentSessionDelegate, NSWindowDelegate, NSTextFieldDelegate>
{
	id <AgentSession> _client;
	AgentEditorContext* _context;
	BOOL _lastWasThought;
	BOOL _atLineStart;
}
@property (nonatomic) NSTextView* transcript;
@property (nonatomic) NSTextField* input;
@property (nonatomic) NSButton* sendButton;
@property (nonatomic) NSButton* includeSelection;
@property (nonatomic) NSTextField* status;
@end

@implementation AgentChatWindowController
- (instancetype)initWithSession:(id <AgentSession>)session context:(AgentEditorContext*)context
{
	NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 640) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
	if(self = [super initWithWindow:window])
	{
		_context     = context;
		_atLineStart = YES;
		_client      = session;
		_client.delegate = self;

		window.title              = [NSString stringWithFormat:@"%@ — %@", session.agentName, context.workspaceFolders.firstObject.lastPathComponent ?: @"TextMate"];
		window.releasedWhenClosed = NO;
		window.delegate           = self;
		window.contentMinSize     = NSMakeSize(360, 300);
		[self buildContent];
		[self placeNextToProjectWindow];
		[self updateStatus];
	}
	return self;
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
	self.status = [NSTextField labelWithString:@""];
	self.status.textColor = NSColor.secondaryLabelColor;
	self.status.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	self.status.lineBreakMode = NSLineBreakByTruncatingTail;

	NSStackView* inputRow = [NSStackView stackViewWithViews:@[ self.input, self.sendButton ]];
	NSStackView* footer   = [NSStackView stackViewWithViews:@[ self.includeSelection, self.status ]];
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

	self.window.contentView = content;
	self.window.initialFirstResponder = self.input;
}

- (void)placeNextToProjectWindow
{
	NSWindow* parent = _context.window;
	NSRect frame = self.window.frame;
	if(!parent)
		return [self.window center];

	NSRect screen = (parent.screen ?: NSScreen.mainScreen).visibleFrame;
	frame.size.height = MIN(NSHeight(parent.frame), NSHeight(screen));
	frame.origin.y    = NSMinY(parent.frame);
	frame.origin.x    = NSMaxX(parent.frame) + 8;
	if(NSMaxX(frame) > NSMaxX(screen))
		frame.origin.x = MAX(NSMinX(screen), NSMinX(parent.frame) - NSWidth(frame) - 8);
	[self.window setFrame:frame display:NO];
}

- (void)shutdown
{
	[_client stop];
	self.window.delegate = nil;
	[self.window close];
}

- (void)windowWillClose:(NSNotification*)aNotification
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
	if(self.input.enabled && self.window.isKeyWindow)
		[self.window makeFirstResponder:self.input];
}

// ======================
// = AgentSessionDelegate  =
// ======================

- (void)agentSession:(id <AgentSession>)session didChangeState:(AgentSessionState)state
{
	// A permission sheet left over from a turn that ended or was cancelled
	// has already been answered with "cancelled".
	if(state != AgentSessionStatePrompting && self.window.attachedSheet)
		[self.window endSheet:self.window.attachedSheet returnCode:NSModalResponseCancel];
	[self updateStatus];
}

- (void)agentSession:(id <AgentSession>)session didReceiveText:(NSString*)text isThought:(BOOL)isThought
{
	if(isThought != _lastWasThought && !_atLineStart)
		[self append:@"\n" attributes:[self bodyAttributes]];
	_lastWasThought = isThought;
	[self append:text attributes:isThought ? [self thoughtAttributes] : [self bodyAttributes]];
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
}

- (void)agentSession:(id <AgentSession>)session didFailWithMessage:(NSString*)message
{
	[self appendBlock:message attributes:[self errorAttributes]];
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

	[self showWindow:self];
	[alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){
		NSInteger index = response - NSAlertFirstButtonReturn;
		completion(index >= 0 && index < (NSInteger)sorted.count ? sorted[index][@"optionId"] : nil);
	}];
}
@end
