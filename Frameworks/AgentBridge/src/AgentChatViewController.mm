#import "AgentChatViewController.h"
#import "AgentEditorContext.h"
#import "AgentSession.h"
#import "AgentDiffReview.h"
#import "AcpPermissionSupport.h"
#import "AnthropicSupport.h"
#import "AcpClient.h"
#import "AgentMarkdown.h"
#import "AgentSessionHistory.h"

// A label drawn over the message box that lets clicks through to it.
@interface AgentPassThroughLabel : NSTextField
@end

@implementation AgentPassThroughLabel
- (NSView*)hitTest:(NSPoint)aPoint { return nil; }
@end

// The rounded box around the composer, redrawn with the appearance. A
// click on the box outside its controls goes to clickHandler.
@interface AgentComposerBox : NSView
@property (nonatomic, copy) void(^appearanceHandler)(void);
@property (nonatomic, copy) void(^clickHandler)(void);
@end

@implementation AgentComposerBox
- (instancetype)initWithFrame:(NSRect)frame
{
	if(self = [super initWithFrame:frame])
	{
		self.wantsLayer = YES;
		self.layer.cornerRadius = 12;
		self.layer.borderWidth  = 1;
	}
	return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

- (void)updateLayer
{
	self.layer.backgroundColor = NSColor.controlBackgroundColor.CGColor;
	self.layer.borderColor     = NSColor.separatorColor.CGColor;
}

- (void)viewDidChangeEffectiveAppearance
{
	[super viewDidChangeEffectiveAppearance];
	if(self.appearanceHandler)
		self.appearanceHandler();
}

- (void)mouseDown:(NSEvent*)anEvent
{
	if(self.clickHandler)
		self.clickHandler();
}
@end

@interface AgentChatViewController () <AgentSessionDelegate, NSTextViewDelegate>
{
	id <AgentSession> _client;
	AgentEditorContext* _context;
	BOOL _lastWasThought;
	BOOL _lastWasUser;
	BOOL _atLineStart;
	NSUInteger _replyStart;       // where the agent reply being streamed starts in the transcript, NSNotFound when none
	NSMutableString* _replyText;  // its Markdown so far
	BOOL _replyRenderScheduled;
	NSTextBlock* _userBlock;      // background of the user's message being shown
	BOOL _sentMessage;            // the tab has been named after the first one
	NSAlert* _permissionAlert;
	AgentDiffReview* _permissionReview;
	NSArray<NSDictionary*>* _configOptions;
	NSDictionary* _modes;
	NSDictionary* _models;
	NSArray<NSDictionary*>* _availableSessions;
}
- (void)showPermissionReviews:(NSArray<NSDictionary*>*)reviews index:(NSUInteger)index agentName:(NSString*)agentName options:(NSArray<NSDictionary*>*)options completion:(void(^)(NSString* optionId))completion;
@property (nonatomic) NSTextView* transcript;
@property (nonatomic) NSTextView* input;
@property (nonatomic) NSTextField* placeholder;
@property (nonatomic) NSLayoutConstraint* inputHeight;
@property (nonatomic) NSButton* sendButton;
@property (nonatomic) NSButton* includeSelection;
@property (nonatomic) NSButton* addButton;
@property (nonatomic) NSButton* configurationButton;
@property (nonatomic) NSTextField* status;
@property (nonatomic) NSView* welcome;      // over the empty transcript
@property (nonatomic) NSTextField* welcomeAgentName;
@property (nonatomic) NSView* quotaBanner;  // above the composer once a model ran out of quota
@property (nonatomic) NSTextField* quotaMessage;
@property (nonatomic) NSButton* upgradeButton;
@end

// Errors that mean the account ran out of requests for this model, as
// opposed to a failure of the agent.
static BOOL IsQuotaMessage (NSString* message)
{
	static NSRegularExpression* regex = [NSRegularExpression regularExpressionWithPattern:@"quota|resource.?exhausted|rate.?limit|too many requests|\\b429\\b" options:NSRegularExpressionCaseInsensitive error:nil];
	return message && [regex firstMatchInString:message options:0 range:NSMakeRange(0, message.length)] != nil;
}

@implementation AgentChatViewController
- (instancetype)initWithSession:(id <AgentSession>)session context:(AgentEditorContext*)context
{
	if(self = [super initWithNibName:nil bundle:nil])
	{
		_context     = context;
		_atLineStart = YES;
		_replyStart  = NSNotFound;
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

// Composer laid out like Antigravity's: a rounded box with the project
// folder and the selection toggle on top, the message (Return sends,
// Shift-Return starts a new line), then "+", the model and effort picker
// and a round send button.
- (void)buildContent
{
	NSScrollView* scrollView = [NSTextView scrollableTextView];
	scrollView.borderType = NSNoBorder;
	self.transcript = scrollView.documentView;
	self.transcript.editable           = NO;
	self.transcript.delegate           = self;
	self.transcript.textContainerInset = NSMakeSize(8, 8);

	// Top of the box: project folder, selection toggle.
	NSImageView* folderIcon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:nil]];
	folderIcon.contentTintColor = NSColor.secondaryLabelColor;
	folderIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightRegular];
	NSTextField* folder = [NSTextField labelWithString:_context.workspaceFolders.firstObject.lastPathComponent ?: @"No project"];
	folder.font          = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	folder.textColor     = NSColor.secondaryLabelColor;
	folder.lineBreakMode = NSLineBreakByTruncatingMiddle;
	folder.toolTip       = _context.workspaceFolders.firstObject.stringByAbbreviatingWithTildeInPath;
	[folder setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	self.includeSelection = [NSButton checkboxWithTitle:@"Selection" target:nil action:nil];
	self.includeSelection.state       = NSControlStateValueOn;
	self.includeSelection.controlSize = NSControlSizeSmall;
	self.includeSelection.font        = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	self.includeSelection.toolTip     = @"Send the editor's selection (or file) with the message";

	NSView* topSpacer = [NSView new];
	[topSpacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSStackView* topRow = [NSStackView stackViewWithViews:@[ folderIcon, folder, topSpacer, self.includeSelection ]];
	topRow.spacing = 4;

	// The message.
	NSScrollView* inputScroll = [NSTextView scrollableTextView];
	inputScroll.borderType      = NSNoBorder;
	inputScroll.drawsBackground = NO;
	inputScroll.hasVerticalScroller = YES;
	inputScroll.autohidesScrollers  = YES;
	self.input = inputScroll.documentView;
	self.input.delegate           = self;
	self.input.drawsBackground    = NO;
	self.input.richText           = NO;
	self.input.allowsUndo         = YES;
	self.input.font               = [NSFont systemFontOfSize:NSFont.systemFontSize + 1];
	self.input.textColor          = NSColor.textColor;
	self.input.textContainerInset = NSMakeSize(0, 2);
	self.input.automaticQuoteSubstitutionEnabled = NO;
	self.input.automaticDashSubstitutionEnabled  = NO;
	self.input.textContainer.lineFragmentPadding = 0;
	self.inputHeight = [inputScroll.heightAnchor constraintEqualToConstant:22];
	self.inputHeight.active = YES;

	self.placeholder = [AgentPassThroughLabel labelWithString:@"Ask anything, @ to mention a file"];
	self.placeholder.font      = self.input.font;
	self.placeholder.textColor = NSColor.placeholderTextColor;
	self.placeholder.lineBreakMode = NSLineBreakByTruncatingTail;
	self.placeholder.translatesAutoresizingMaskIntoConstraints = NO;
	// NSScrollView lays out its own subviews: the placeholder goes in a
	// container over it.
	NSView* inputArea = [NSView new];
	inputScroll.translatesAutoresizingMaskIntoConstraints = NO;
	[inputArea addSubview:inputScroll];
	[inputArea addSubview:self.placeholder];
	[NSLayoutConstraint activateConstraints:@[
		[inputScroll.leadingAnchor constraintEqualToAnchor:inputArea.leadingAnchor],
		[inputScroll.trailingAnchor constraintEqualToAnchor:inputArea.trailingAnchor],
		[inputScroll.topAnchor constraintEqualToAnchor:inputArea.topAnchor],
		[inputScroll.bottomAnchor constraintEqualToAnchor:inputArea.bottomAnchor],
		[self.placeholder.leadingAnchor constraintEqualToAnchor:inputArea.leadingAnchor],
		[self.placeholder.topAnchor constraintEqualToAnchor:inputArea.topAnchor constant:2],
		[self.placeholder.trailingAnchor constraintLessThanOrEqualToAnchor:inputArea.trailingAnchor],
	]];
	[self.placeholder setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	// Bottom of the box: +, model, send.
	self.addButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"Add"] target:self action:@selector(showAddMenu:)];
	self.addButton.bordered = NO;
	self.addButton.toolTip  = @"Add context or resume a session";

	self.configurationButton = [NSButton buttonWithTitle:@"" target:self action:@selector(showConfigurationMenu:)];
	self.configurationButton.bordered      = NO;
	self.configurationButton.image         = [NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:nil];
	self.configurationButton.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:9 weight:NSFontWeightSemibold];
	self.configurationButton.imagePosition = NSImageTrailing;
	self.configurationButton.toolTip       = @"Model, thinking effort and mode";
	self.configurationButton.hidden        = YES;
	[self.configurationButton setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	self.sendButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.up" accessibilityDescription:@"Send"] target:self action:@selector(sendOrStop:)];
	self.sendButton.bordered = NO;
	self.sendButton.wantsLayer = YES;
	self.sendButton.layer.cornerRadius = 13;
	self.sendButton.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightBold];
	[NSLayoutConstraint activateConstraints:@[
		[self.sendButton.widthAnchor constraintEqualToConstant:26],
		[self.sendButton.heightAnchor constraintEqualToConstant:26],
	]];

	NSView* bottomSpacer = [NSView new];
	[bottomSpacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSStackView* bottomRow = [NSStackView stackViewWithViews:@[ self.addButton, self.configurationButton, bottomSpacer, self.sendButton ]];
	bottomRow.spacing = 6;

	NSStackView* boxStack = [NSStackView stackViewWithViews:@[ topRow, inputArea, bottomRow ]];
	boxStack.orientation = NSUserInterfaceLayoutOrientationVertical;
	boxStack.spacing     = 6;
	boxStack.edgeInsets  = NSEdgeInsetsMake(8, 10, 8, 8);
	boxStack.translatesAutoresizingMaskIntoConstraints = NO;
	for(NSView* view in @[ topRow, inputArea, bottomRow ])
		[view.widthAnchor constraintEqualToAnchor:boxStack.widthAnchor constant:-18].active = YES;

	AgentComposerBox* box = [AgentComposerBox new];
	__weak AgentChatViewController* weakSelf = self;
	box.appearanceHandler = ^{ [weakSelf updateSendButton]; };
	box.clickHandler      = ^{ [weakSelf focusInput]; };
	[box addSubview:boxStack];
	[NSLayoutConstraint activateConstraints:@[
		[boxStack.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
		[boxStack.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
		[boxStack.topAnchor constraintEqualToAnchor:box.topAnchor],
		[boxStack.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
	]];

	self.status = [NSTextField labelWithString:@""];
	self.status.textColor = NSColor.secondaryLabelColor;
	self.status.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	self.status.lineBreakMode = NSLineBreakByTruncatingTail;
	[self.status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	self.quotaBanner = [self makeQuotaBanner];
	self.quotaBanner.hidden = YES;

	NSStackView* bottom = [NSStackView stackViewWithViews:@[ self.status, self.quotaBanner, box ]];
	bottom.orientation = NSUserInterfaceLayoutOrientationVertical;
	bottom.alignment   = NSLayoutAttributeLeading;
	bottom.spacing     = 6;
	bottom.edgeInsets  = NSEdgeInsetsMake(6, 8, 8, 8);
	bottom.detachesHiddenViews = YES;
	for(NSView* view in @[ self.quotaBanner, box ])
		[view.widthAnchor constraintEqualToAnchor:bottom.widthAnchor constant:-16].active = YES;

	// The transcript and, over it while it is empty, the greeting.
	NSView* transcriptArea = [NSView new];
	transcriptArea.clipsToBounds = YES;
	scrollView.translatesAutoresizingMaskIntoConstraints = NO;
	self.welcome = [self makeWelcomeView];
	[transcriptArea addSubview:scrollView];
	[transcriptArea addSubview:self.welcome];
	[NSLayoutConstraint activateConstraints:@[
		[scrollView.leadingAnchor constraintEqualToAnchor:transcriptArea.leadingAnchor],
		[scrollView.trailingAnchor constraintEqualToAnchor:transcriptArea.trailingAnchor],
		[scrollView.topAnchor constraintEqualToAnchor:transcriptArea.topAnchor],
		[scrollView.bottomAnchor constraintEqualToAnchor:transcriptArea.bottomAnchor],
		[self.welcome.centerXAnchor constraintEqualToAnchor:transcriptArea.centerXAnchor],
		[self.welcome.centerYAnchor constraintEqualToAnchor:transcriptArea.centerYAnchor constant:-20],
		[self.welcome.leadingAnchor constraintGreaterThanOrEqualToAnchor:transcriptArea.leadingAnchor constant:16],
		[self.welcome.trailingAnchor constraintLessThanOrEqualToAnchor:transcriptArea.trailingAnchor constant:-16],
		[self.welcome.topAnchor constraintGreaterThanOrEqualToAnchor:transcriptArea.topAnchor constant:8],
	]];

	NSStackView* content = [NSStackView stackViewWithViews:@[ transcriptArea, bottom ]];
	content.orientation = NSUserInterfaceLayoutOrientationVertical;
	content.spacing     = 0;
	for(NSView* view in @[ transcriptArea, bottom ])
		[view.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
	[transcriptArea setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];
	[transcriptArea setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];

	self.view = content;
	[self updateSendButton];
}

// Shown while the transcript is empty: a greeting with the user's first name.
- (NSView*)makeWelcomeView
{
	NSImageView* icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"sparkles" accessibilityDescription:nil]];
	icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:40 weight:NSFontWeightLight];
	icon.contentTintColor    = NSColor.tertiaryLabelColor;

	NSString* firstName = [NSFullUserName() componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet].firstObject;
	NSString* greeting  = firstName.length ? [NSString stringWithFormat:@"Good to see you, %@. What\u2019s next?", firstName] : @"What\u2019s next?";
	NSTextField* title = [NSTextField wrappingLabelWithString:greeting];
	title.font      = [NSFont systemFontOfSize:20 weight:NSFontWeightRegular];
	title.textColor = NSColor.labelColor;
	title.alignment = NSTextAlignmentCenter;

	NSTextField* subtitle = [NSTextField labelWithString:@""];
	self.welcomeAgentName = subtitle; // the agent reports its name once started
	subtitle.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	subtitle.textColor = NSColor.secondaryLabelColor;

	NSStackView* stack = [NSStackView stackViewWithViews:@[ icon, title, subtitle ]];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.alignment   = NSLayoutAttributeCenterX;
	stack.spacing     = 10;
	[stack setCustomSpacing:16 afterView:icon];
	stack.translatesAutoresizingMaskIntoConstraints = NO;
	return stack;
}

- (void)updateWelcome
{
	self.welcome.hidden = self.transcript.textStorage.length != 0;
}

// "Model quota reached": the agent's message, then a way to switch model
// and, when the plan has one, the upgrade page.
- (NSView*)makeQuotaBanner
{
	NSImageView* icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"exclamationmark.bubble" accessibilityDescription:nil]];
	icon.contentTintColor = NSColor.systemYellowColor;
	NSTextField* heading = [NSTextField labelWithString:@"Model quota reached"];
	heading.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightMedium];
	heading.textColor = NSColor.secondaryLabelColor;
	NSButton* close = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Dismiss"] target:self action:@selector(dismissQuotaBanner:)];
	close.bordered = NO;
	close.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:9 weight:NSFontWeightSemibold];
	NSView* headerSpacer = [NSView new];
	[headerSpacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSStackView* header = [NSStackView stackViewWithViews:@[ icon, heading, headerSpacer, close ]];
	header.spacing = 6;

	self.quotaMessage = [NSTextField wrappingLabelWithString:@""];
	self.quotaMessage.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
	self.quotaMessage.selectable = YES;
	[self.quotaMessage setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSButton* other = [NSButton buttonWithTitle:@"Select Another Model" target:self action:@selector(selectAnotherModel:)];
	self.upgradeButton = [NSButton buttonWithTitle:@"Upgrade" target:self action:@selector(openUpgradeFromBanner:)];
	self.upgradeButton.bezelColor = NSColor.controlAccentColor;
	NSView* buttonSpacer = [NSView new];
	[buttonSpacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSStackView* buttons = [NSStackView stackViewWithViews:@[ buttonSpacer, other, self.upgradeButton ]];
	buttons.detachesHiddenViews = YES;

	NSStackView* stack = [NSStackView stackViewWithViews:@[ header, self.quotaMessage, buttons ]];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.spacing     = 6;
	stack.edgeInsets  = NSEdgeInsetsMake(8, 10, 8, 8);
	stack.translatesAutoresizingMaskIntoConstraints = NO;
	for(NSView* view in @[ header, self.quotaMessage, buttons ])
		[view.widthAnchor constraintEqualToAnchor:stack.widthAnchor constant:-18].active = YES;

	AgentComposerBox* box = [AgentComposerBox new];
	[box addSubview:stack];
	[NSLayoutConstraint activateConstraints:@[
		[stack.leadingAnchor constraintEqualToAnchor:box.leadingAnchor],
		[stack.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
		[stack.topAnchor constraintEqualToAnchor:box.topAnchor],
		[stack.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
	]];
	return box;
}

- (NSURL*)upgradeURL
{
	NSDictionary* tier = [_client respondsToSelector:@selector(accountTier)] ? [(AcpClient*)_client accountTier] : nil;
	return [tier[@"upgradeUri"] isKindOfClass:[NSString class]] ? [NSURL URLWithString:tier[@"upgradeUri"]] : nil;
}

- (void)showQuotaBanner:(NSString*)message
{
	self.quotaMessage.stringValue = message;
	self.upgradeButton.hidden     = self.upgradeURL == nil;
	self.quotaBanner.hidden       = NO;
}

- (void)dismissQuotaBanner:(id)sender
{
	self.quotaBanner.hidden = YES;
}

- (void)selectAnotherModel:(id)sender
{
	if(!self.configurationButton.hidden)
		[self showConfigurationMenu:self.configurationButton];
}

- (void)openUpgradeFromBanner:(id)sender
{
	if(NSURL* url = self.upgradeURL)
		[NSWorkspace.sharedWorkspace openURL:url];
}

// The message box grows with its text, up to eight lines, then scrolls.
- (void)updateInputHeight
{
	NSLayoutManager* layoutManager = self.input.layoutManager;
	[layoutManager ensureLayoutForTextContainer:self.input.textContainer];
	CGFloat lineHeight = [layoutManager defaultLineHeightForFont:self.input.font];
	CGFloat used = NSHeight([layoutManager usedRectForTextContainer:self.input.textContainer]);
	CGFloat inset = 2 * self.input.textContainerInset.height;
	self.inputHeight.constant = MIN(MAX(used, lineHeight), 8 * lineHeight) + inset;
}

- (BOOL)hasMessage
{
	return [self.input.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length != 0;
}

- (void)updateSendButton
{
	BOOL busy = _client.state == AgentSessionStatePrompting;
	BOOL active = busy || (self.hasMessage && _client.state != AgentSessionStateStarting);
	self.sendButton.image   = [NSImage imageWithSystemSymbolName:busy ? @"stop.fill" : @"arrow.up" accessibilityDescription:busy ? @"Stop" : @"Send"];
	self.sendButton.toolTip = busy ? @"Stop the agent" : @"Send (Return)";
	self.sendButton.enabled = _client.state != AgentSessionStateStarting;
	[self.sendButton.effectiveAppearance performAsCurrentDrawingAppearance:^{
		self.sendButton.layer.backgroundColor = (active ? NSColor.controlAccentColor : NSColor.quaternaryLabelColor).CGColor;
	}];
	self.sendButton.contentTintColor = active ? NSColor.whiteColor : NSColor.tertiaryLabelColor;
}

// Links in replies come from the agent, which may have read anything: only
// web and mail links open, never file:// or an app's own URL scheme.
- (BOOL)textView:(NSTextView*)textView clickedOnLink:(id)link atIndex:(NSUInteger)charIndex
{
	if(textView != self.transcript)
		return NO;
	NSURL* url = [link isKindOfClass:[NSURL class]] ? link : ([link isKindOfClass:[NSString class]] ? [NSURL URLWithString:link] : nil);
	NSString* scheme = url.scheme.lowercaseString;
	if([@[ @"http", @"https", @"mailto" ] containsObject:scheme ?: @""])
		[NSWorkspace.sharedWorkspace openURL:url];
	else
		NSBeep();
	return YES;
}

- (void)textDidChange:(NSNotification*)aNotification
{
	if(aNotification.object == self.input)
		[self messageDidChange];
}

- (void)messageDidChange
{
	self.placeholder.hidden = self.input.string.length != 0;
	[self updateInputHeight];
	[self updateSendButton];
}

- (BOOL)textView:(NSTextView*)textView doCommandBySelector:(SEL)selector
{
	if(textView != self.input || selector != @selector(insertNewline:))
		return NO;
	if(NSApp.currentEvent.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagOption))
		[textView insertNewlineIgnoringFieldEditor:nil];
	else
		[self send:textView];
	return YES;
}

- (void)setMessage:(NSString*)text
{
	self.input.string = text;
	[self messageDidChange];
}

- (BOOL)isBusy
{
	return _client.state == AgentSessionStatePrompting || _client.state == AgentSessionStateStarting;
}

- (void)insertReference:(NSString*)text
{
	[self view]; // loads the controls
	self.includeSelection.state = NSControlStateValueOn;
	NSString* current = self.input.string;
	NSString* separator = current.length && ![current hasSuffix:@" "] && ![current hasSuffix:@"\n"] ? @" " : @"";
	[self setMessage:[NSString stringWithFormat:@"%@%@%@", current, separator, text]];
	[self focusInput];
	[self.input moveToEndOfDocument:nil];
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

- (BOOL)isScrolledToBottom
{
	NSScrollView* scrollView = self.transcript.enclosingScrollView;
	return NSMaxY(scrollView.contentView.bounds) >= NSHeight(self.transcript.frame) - 20;
}

// The agent's reply is kept as Markdown and rendered again (at most once per
// run loop pass) as it streams in; anything else appended ends it.
- (void)appendReplyText:(NSString*)text
{
	if(_replyStart == NSNotFound)
	{
		_replyStart = self.transcript.textStorage.length;
		_replyText  = [NSMutableString string];
	}
	[_replyText appendString:text];
	if(_replyRenderScheduled)
		return;
	_replyRenderScheduled = YES;
	dispatch_async(dispatch_get_main_queue(), ^{
		[self renderReply];
	});
}

- (void)renderReply
{
	_replyRenderScheduled = NO;
	if(_replyStart == NSNotFound)
		return;
	NSTextStorage* storage = self.transcript.textStorage;
	BOOL atBottom = self.isScrolledToBottom;
	NSAttributedString* rendered = AgentMarkdownAttributedString(_replyText, [NSFont systemFontOfSize:NSFont.systemFontSize]);
	[storage replaceCharactersInRange:NSMakeRange(_replyStart, storage.length - _replyStart) withAttributedString:rendered];
	self.welcome.hidden = YES;
	_atLineStart = _replyText.length == 0 || [_replyText hasSuffix:@"\n"];
	if(atBottom)
		[self.transcript scrollRangeToVisible:NSMakeRange(storage.length, 0)];
}

- (void)endReply
{
	if(_replyStart == NSNotFound)
		return;
	[self renderReply];
	_replyStart = NSNotFound;
	_replyText  = nil;
}

- (void)append:(NSString*)text attributes:(NSDictionary*)attributes
{
	if(!text.length)
		return;
	[self endReply];
	NSTextStorage* storage = self.transcript.textStorage;
	NSScrollView* scrollView = self.transcript.enclosingScrollView;
	BOOL atBottom = NSMaxY(scrollView.contentView.bounds) >= NSHeight(self.transcript.frame) - 20;

	[storage appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attributes]];
	self.welcome.hidden = YES;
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
// The user's messages sit in a shaded block, inset from the left.
- (NSDictionary*)userAttributes
{
	if(!_userBlock)
	{
		_userBlock = [NSTextBlock new];
		_userBlock.backgroundColor = NSColor.quaternarySystemFillColor;
		[_userBlock setValue:100 type:NSTextBlockPercentageValueType forDimension:NSTextBlockWidth]; // a block without a width is as narrow as a letter
		[_userBlock setWidth:8 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding];
		[_userBlock setWidth:8 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMinYEdge];
		[_userBlock setWidth:8 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMaxYEdge];
		[_userBlock setWidth:32 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMinXEdge];
	}
	NSMutableParagraphStyle* style = [NSMutableParagraphStyle new];
	style.textBlocks = @[ _userBlock ];
	return @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.systemFontSize], NSForegroundColorAttributeName: NSColor.textColor, NSParagraphStyleAttributeName: style };
}

// The time it was sent, small and right-aligned above the message. Messages
// replayed when a session is resumed come without one: ACP does not say
// when they were sent.
- (void)appendTimestamp:(NSDate*)date
{
	static NSDateFormatter* formatter = ^{
		NSDateFormatter* formatter = [NSDateFormatter new];
		formatter.dateStyle = NSDateFormatterNoStyle;
		formatter.timeStyle = NSDateFormatterMediumStyle;
		return formatter;
	}();
	NSMutableParagraphStyle* style = [NSMutableParagraphStyle new];
	style.alignment              = NSTextAlignmentRight;
	style.paragraphSpacingBefore = 8;
	[self appendBlock:[formatter stringFromDate:date] attributes:@{
		NSFontAttributeName:            [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize - 1 weight:NSFontWeightRegular],
		NSForegroundColorAttributeName: NSColor.tertiaryLabelColor,
		NSParagraphStyleAttributeName:  style,
	}];
}

- (void)appendUserMessage:(NSString*)text
{
	[self appendTimestamp:NSDate.date];
	_userBlock = nil; // a block of its own
	[self appendBlock:text attributes:[self userAttributes]];
	_lastWasUser = NO;
}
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
	NSString* text = [self.input.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	if(!text.length || _client.state == AgentSessionStatePrompting || _client.state == AgentSessionStateStarting)
		return;

	[self setMessage:@""];
	[self appendUserMessage:text];
	if(!_sentMessage && self.titleHandler)
		self.titleHandler(AgentTabTitleForPrompt(text), NO);
	_sentMessage = YES;
	[_client sendPrompt:text includeSelection:self.includeSelection.state == NSControlStateValueOn];
}

- (void)updateStatus
{
	[self updateSendButton];
	self.welcomeAgentName.stringValue = _client.agentName ?: @"";

	switch(_client.state)
	{
		case AgentSessionStateIdle:      self.status.stringValue = @"Not started"; break;
		case AgentSessionStateStarting:  self.status.stringValue = @"Starting agent…"; break;
		case AgentSessionStateReady:     self.status.stringValue = [NSString stringWithFormat:@"%@ ready", _client.agentName]; break;
		case AgentSessionStatePrompting: self.status.stringValue = [NSString stringWithFormat:@"%@ is working…", _client.agentName]; break;
	}
	NSResponder* responder = self.view.window.firstResponder;
	BOOL focusInPane = [responder isKindOfClass:[NSView class]] && [(NSView*)responder isDescendantOf:self.view];
	if(focusInPane && responder != self.input)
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
	if(isThought)
		[self append:text attributes:[self thoughtAttributes]];
	else
		[self appendReplyText:text];
}

- (void)agentSession:(id <AgentSession>)session didReceiveUserText:(NSString*)text isFirstChunk:(BOOL)isFirstChunk
{
	if(isFirstChunk)
	{
		_userBlock = nil;
		if(!_atLineStart)
			[self append:@"\n" attributes:[self bodyAttributes]];
	}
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
	if(IsQuotaMessage(message))
		[self showQuotaBanner:message];
	else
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
	[self updateConfigurationTitle];
}

- (void)agentSession:(id <AgentSession>)session didUpdateTitle:(NSString*)title
{
	if(self.titleHandler)
		self.titleHandler(title, YES);
}

- (void)agentSession:(id <AgentSession>)session didUpdateAvailableSessions:(NSArray<NSDictionary*>*)sessions
{
	NSMutableArray* previousSessions = [NSMutableArray array];
	NSString* currentSessionId = [(AcpClient*)_client currentSessionId];
	for(NSDictionary* candidate in sessions)
		if([candidate isKindOfClass:[NSDictionary class]] && [candidate[@"sessionId"] isKindOfClass:[NSString class]] && ![candidate[@"sessionId"] isEqual:currentSessionId])
			[previousSessions addObject:candidate];
	_availableSessions = previousSessions;
}

// "+": the selection toggle and a reference to the current file. Previous
// sessions are in the pane's history button.
- (void)showAddMenu:(NSButton*)sender
{
	NSMenu* menu = [NSMenu new];
	NSMenuItem* selection = [menu addItemWithTitle:@"Include Selection" action:@selector(toggleIncludeSelection:) keyEquivalent:@""];
	selection.target = self;
	selection.state  = self.includeSelection.state;

	NSMenuItem* mention = [menu addItemWithTitle:@"Mention Current File" action:@selector(mentionCurrentFile:) keyEquivalent:@""];
	mention.target  = self;
	mention.enabled = _context.currentSelection.path != nil;
	menu.autoenablesItems = NO;

	[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
}

- (void)toggleIncludeSelection:(id)sender
{
	self.includeSelection.state = self.includeSelection.state == NSControlStateValueOn ? NSControlStateValueOff : NSControlStateValueOn;
}

- (void)mentionCurrentFile:(id)sender
{
	if(NSString* path = _context.currentSelection.path)
		[self insertReference:[AgentMentionText(path, _context.workspaceFolders, -1, 0, 0) stringByAppendingString:@" "]];
}

- (BOOL)canResumeSessions
{
	return [_client respondsToSelector:@selector(resumeSession:)];
}

- (NSArray<NSDictionary*>*)previousSessions
{
	NSMutableArray* sessions = [NSMutableArray array];
	for(NSDictionary* session in _availableSessions)
	{
		if([session[@"sessionId"] isKindOfClass:[NSString class]] && ![session[@"sessionId"] isEqual:((AcpClient*)_client).currentSessionId])
			[sessions addObject:session];
	}
	return sessions;
}

- (NSString*)currentSessionId
{
	return [_client respondsToSelector:@selector(currentSessionId)] ? [(AcpClient*)_client currentSessionId] : nil;
}

- (void)resumeSessionWhenReady:(NSDictionary*)session
{
	if(![_client respondsToSelector:@selector(resumeSessionWhenReady:)])
		return;
	[self prepareToResume:session];
	[(AcpClient*)_client resumeSessionWhenReady:session];
}

- (void)resumePreviousSession:(NSDictionary*)session
{
	[self prepareToResume:session];
	if([_client respondsToSelector:@selector(resumeSession:)])
		[(AcpClient*)_client resumeSession:session];
}

// The transcript is replaced by the session the agent replays.
- (void)prepareToResume:(NSDictionary*)session
{
	_sentMessage = YES; // named after the resumed session
	if([session[@"title"] isKindOfClass:[NSString class]] && [session[@"title"] length] && self.titleHandler)
		self.titleHandler(AgentTabTitleForPrompt(session[@"title"]), YES);
	_replyStart = NSNotFound;
	_replyText  = nil;
	[self.transcript.textStorage setAttributedString:[NSAttributedString new]];
	[self updateWelcome];
	_atLineStart = YES;
	_lastWasUser = NO;
	_lastWasThought = NO;
	NSString* title = [session[@"title"] isKindOfClass:[NSString class]] ? session[@"title"] : @"Previous session";
	[self appendBlock:[NSString stringWithFormat:@"Resuming: %@", title] attributes:[self metaAttributes]];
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

- (NSDictionary*)configOptionWithCategory:(NSString*)category
{
	for(NSDictionary* option in _configOptions)
	{
		if([option[@"type"] isEqual:@"select"] && [option[@"options"] isKindOfClass:[NSArray class]] && [option[@"id"] isKindOfClass:[NSString class]] && [(option[@"category"] ?: option[@"id"]) isEqual:category])
			return option;
	}
	return nil;
}

- (NSString*)currentNameOfOption:(NSDictionary*)option
{
	for(NSDictionary* value in [self flattenedOptions:option[@"options"]])
		if([value[@"value"] isEqual:option[@"currentValue"]]) return value[@"name"];
	return [option[@"currentValue"] isKindOfClass:[NSString class]] ? option[@"currentValue"] : nil;
}

- (NSString*)currentLegacyModelName
{
	for(NSDictionary* model in [_models[@"availableModels"] isKindOfClass:[NSArray class]] ? _models[@"availableModels"] : @[ ])
		if([model[@"modelId"] isEqual:_models[@"currentModelId"]]) return model[@"name"];
	return nil;
}

// "Gemini 4 Hydrogen High ⌄": the model, then the thinking effort dimmed.
- (void)updateConfigurationTitle
{
	NSDictionary* model   = [self configOptionWithCategory:@"model"];
	NSDictionary* thought = [self configOptionWithCategory:@"thought_level"];
	NSDictionary* mode    = [self configOptionWithCategory:@"mode"];
	NSString* modelName   = model ? [self currentNameOfOption:model] : [self currentLegacyModelName];
	NSString* effortName  = thought ? [self currentNameOfOption:thought] : nil;
	if(!modelName)
		modelName = mode ? [self currentNameOfOption:mode] : @"Settings";

	NSFont* font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
	NSMutableAttributedString* title = [[NSMutableAttributedString alloc] initWithString:modelName attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.labelColor }];
	if(effortName.length)
		[title appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:effortName] attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.systemFontSize], NSForegroundColorAttributeName: NSColor.secondaryLabelColor }]];
	[title appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:@{ NSFontAttributeName: font }]];
	self.configurationButton.attributedTitle = title;

	NSString* modeName = mode ? [self currentNameOfOption:mode] : nil;
	self.configurationButton.toolTip = modeName ? [NSString stringWithFormat:@"Model, thinking effort and mode (%@)", modeName] : @"Model, thinking effort and mode";
}

- (NSMenuItem*)menuItemForValue:(NSDictionary*)value ofOption:(NSDictionary*)option
{
	NSString* valueId = value[@"value"], *name = value[@"name"];
	if(![valueId isKindOfClass:[NSString class]] || ![name isKindOfClass:[NSString class]])
		return nil;
	NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:name action:@selector(selectConfigurationValue:) keyEquivalent:@""];
	item.target = self;
	item.representedObject = @{ @"kind": @"config", @"id": option[@"id"], @"value": valueId };
	item.state = [valueId isEqual:option[@"currentValue"]] ? NSControlStateValueOn : NSControlStateValueOff;
	if([value[@"description"] isKindOfClass:[NSString class]])
	{
		if(@available(macOS 14.4, *))
			item.subtitle = value[@"description"];
		else
			item.toolTip = value[@"description"];
	}
	return item;
}

- (void)addLegacyValues:(NSArray*)values identifierKey:(NSString*)identifierKey current:(id)current kind:(NSString*)kind header:(NSString*)header toMenu:(NSMenu*)menu
{
	if(![values isKindOfClass:[NSArray class]] || !values.count)
		return;
	[menu addItem:[NSMenuItem sectionHeaderWithTitle:header]];
	for(NSDictionary* value in values)
	{
		NSString* valueId = value[identifierKey], *name = value[@"name"];
		if(![valueId isKindOfClass:[NSString class]] || ![name isKindOfClass:[NSString class]]) continue;
		NSMenuItem* item = [menu addItemWithTitle:name action:@selector(selectConfigurationValue:) keyEquivalent:@""];
		item.target = self;
		item.representedObject = @{ @"kind": kind, @"id": valueId };
		item.state = [valueId isEqual:current] ? NSControlStateValueOn : NSControlStateValueOff;
		if([value[@"description"] isKindOfClass:[NSString class]])
		{
			if(@available(macOS 14.4, *))
				item.subtitle = value[@"description"];
			else
				item.toolTip = value[@"description"];
		}
	}
}

// Model (the current one opens the thinking effort), Mode, the agent's other
// choices, then the account's plan.
- (void)showConfigurationMenu:(NSButton*)sender
{
	NSMenu* menu = [NSMenu new];
	NSDictionary* model   = [self configOptionWithCategory:@"model"];
	NSDictionary* thought = [self configOptionWithCategory:@"thought_level"];
	NSDictionary* mode    = [self configOptionWithCategory:@"mode"];

	NSMenu* effortMenu = nil;
	if(thought)
	{
		effortMenu = [NSMenu new];
		[effortMenu addItem:[NSMenuItem sectionHeaderWithTitle:thought[@"name"] ?: @"Thinking Effort"]];
		for(NSDictionary* value in [self flattenedOptions:thought[@"options"]])
			if(NSMenuItem* item = [self menuItemForValue:value ofOption:thought]) [effortMenu addItem:item];
	}

	if(model)
	{
		[menu addItem:[NSMenuItem sectionHeaderWithTitle:model[@"name"] ?: @"Model"]];
		for(NSDictionary* value in [self flattenedOptions:model[@"options"]])
		{
			NSMenuItem* item = [self menuItemForValue:value ofOption:model];
			if(!item) continue;
			if(effortMenu && item.state == NSControlStateValueOn)
			{
				NSString* effortName = [self currentNameOfOption:thought];
				item.title   = effortName ? [NSString stringWithFormat:@"%@ — %@", item.title, effortName] : item.title;
				item.submenu = effortMenu;
				effortMenu   = nil;
			}
			[menu addItem:item];
		}
	}
	else
	{
		[self addLegacyValues:_models[@"availableModels"] identifierKey:@"modelId" current:_models[@"currentModelId"] kind:@"model" header:@"Model" toMenu:menu];
	}
	if(effortMenu) // no current model to hang it on
	{
		NSMenuItem* parent = [menu addItemWithTitle:[NSString stringWithFormat:@"%@: %@", thought[@"name"] ?: @"Thinking Effort", [self currentNameOfOption:thought] ?: @""] action:nil keyEquivalent:@""];
		parent.submenu = effortMenu;
	}

	if(mode)
	{
		[menu addItem:[NSMenuItem sectionHeaderWithTitle:mode[@"name"] ?: @"Mode"]];
		for(NSDictionary* value in [self flattenedOptions:mode[@"options"]])
			if(NSMenuItem* item = [self menuItemForValue:value ofOption:mode]) [menu addItem:item];
	}
	else
	{
		[self addLegacyValues:_modes[@"availableModes"] identifierKey:@"id" current:_modes[@"currentModeId"] kind:@"mode" header:@"Mode" toMenu:menu];
	}

	BOOL addedSeparator = NO;
	for(NSDictionary* option in _configOptions)
	{
		if(![option[@"type"] isEqual:@"select"] || ![option[@"options"] isKindOfClass:[NSArray class]] || ![option[@"id"] isKindOfClass:[NSString class]]) continue;
		if(option == model || option == thought || option == mode) continue;
		if(!addedSeparator)
			[menu addItem:NSMenuItem.separatorItem];
		addedSeparator = YES;
		NSMenu* submenu = [NSMenu new];
		for(NSDictionary* value in [self flattenedOptions:option[@"options"]])
			if(NSMenuItem* item = [self menuItemForValue:value ofOption:option]) [submenu addItem:item];
		NSMenuItem* parent = [menu addItemWithTitle:[NSString stringWithFormat:@"%@: %@", option[@"name"] ?: option[@"id"], [self currentNameOfOption:option] ?: @""] action:nil keyEquivalent:@""];
		parent.submenu = submenu;
	}

	NSDictionary* tier = [_client respondsToSelector:@selector(accountTier)] ? [(AcpClient*)_client accountTier] : nil;
	if(tier)
	{
		[menu addItem:NSMenuItem.separatorItem];
		NSMenuItem* plan = [menu addItemWithTitle:tier[@"name"] action:nil keyEquivalent:@""];
		plan.enabled = NO;
		if([tier[@"upgradeUri"] isKindOfClass:[NSString class]] && [NSURL URLWithString:tier[@"upgradeUri"]])
		{
			NSMenuItem* upgrade = [menu addItemWithTitle:@"Upgrade…" action:@selector(openUpgradePage:) keyEquivalent:@""];
			upgrade.target = self;
			upgrade.representedObject = [NSURL URLWithString:tier[@"upgradeUri"]];
		}
	}
	menu.autoenablesItems = NO;
	if(menu.numberOfItems)
		[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
}

- (void)openUpgradePage:(NSMenuItem*)sender
{
	[NSWorkspace.sharedWorkspace openURL:sender.representedObject];
}

- (void)selectConfigurationValue:(NSMenuItem*)sender
{
	NSDictionary* selection = sender.representedObject;
	NSString* kind = selection[@"kind"], *identifier = selection[@"id"];
	if([kind isEqual:@"model"] || [identifier isEqual:@"model"] || [identifier isEqual:@"thought_level"])
		[self dismissQuotaBanner:nil]; // the new model has its own quota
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
