#import "AgentPaneController.h"
#import "AgentEditorContext.h"
#import "AgentTerminalView.h"
#import "AgentSessionHistory.h"
#import <OakAppKit/OakUIConstructionFunctions.h>
#import "AgentChatViewController.h"
#import "AnthropicAgent.h"
#import "AcpClient.h"
#import <Preferences/Keys.h>
#import <Preferences/AgentKeychain.h>
#import <Preferences/AgentInstallations.h>
#import <Preferences/AgentCustomAgents.h>

static NSString* const kUserDefaultsAgentPaneAgentKey = @"agentPaneAgent";

// ==========
// = Agents =
// ==========

typedef NS_ENUM(NSInteger, AgentPaneAgentKind) {
	AgentPaneAgentKindTerminal,  // a CLI agent in the embedded terminal
	AgentPaneAgentKindAnthropic, // the chat view over AnthropicAgent
	AgentPaneAgentKindACP,       // the chat view over AcpClient
};

@interface AgentPaneAgent : NSObject
@property (nonatomic) AgentPaneAgentKind kind;
@property (nonatomic) NSString* identifier;
@property (nonatomic) NSString* title;
@property (nonatomic) NSString* command;
@property (nonatomic, getter = isCustom) BOOL custom; // added in Settings
- (NSImage*)iconOfSize:(CGFloat)size;
@end

@implementation AgentPaneAgent
// The icon of the agent's app when it is installed (nothing is bundled with
// TextMate), else a symbol.
- (NSImage*)iconOfSize:(CGFloat)size
{
	static NSDictionary<NSString*, NSArray<NSString*>*>* const bundleIdentifiers = @{
		@"claude":        @[ @"com.anthropic.claudefordesktop" ],
		@"claude-acp":    @[ @"com.anthropic.claudefordesktop" ],
		@"anthropic-api": @[ @"com.anthropic.claudefordesktop" ],
		@"antigravity":   @[ @"com.google.antigravity", @"com.google.antigravity-ide" ],
		@"codex":         @[ @"com.openai.codex", @"com.openai.chat" ],
	};
	static NSDictionary<NSString*, NSString*>* const symbols = @{
		@"claude":        @"asterisk",
		@"claude-acp":    @"asterisk",
		@"anthropic-api": @"key",
		@"antigravity":   @"sparkles",
		@"gemini":        @"sparkle",
		@"codex":         @"chevron.left.forwardslash.chevron.right",
	};
	static NSMutableDictionary<NSString*, NSImage*>* cache = [NSMutableDictionary dictionary];

	NSString* key = [NSString stringWithFormat:@"%@-%g", _identifier, size];
	if(NSImage* icon = cache[key])
		return icon;

	NSImage* icon = nil;
	for(NSString* bundleIdentifier in bundleIdentifiers[_identifier])
	{
		if(NSURL* url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundleIdentifier])
		{
			icon = [[NSWorkspace.sharedWorkspace iconForFile:url.path] copy];
			break;
		}
	}
	if(!icon)
	{
		NSImage* symbol = [NSImage imageWithSystemSymbolName:symbols[_identifier] ?: @"puzzlepiece.extension" accessibilityDescription:_title];
		NSImageSymbolConfiguration* configuration = [NSImageSymbolConfiguration configurationWithPointSize:size - 3 weight:NSFontWeightMedium];
		configuration = [configuration configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:NSColor.secondaryLabelColor]];
		icon = [symbol imageWithSymbolConfiguration:configuration]; // colored: a template image would draw black in a menu title
	}
	icon.size = NSMakeSize(size, size);
	cache[key] = icon;
	return icon;
}

+ (instancetype)agentWithIdentifier:(NSString*)identifier title:(NSString*)title command:(NSString*)command
{
	AgentPaneAgent* agent = [self new];
	agent.identifier = identifier;
	agent.title      = title;
	agent.command    = command;
	return agent;
}

+ (NSArray<AgentPaneAgent*>*)terminalAgents
{
	static NSArray* agents = ^{
		NSMutableArray* result = [NSMutableArray array];
		for(AgentInstallation* installation in AgentInstallations.agents)
		if(![installation.identifier isEqualToString:@"antigravity"] && ![installation.identifier isEqualToString:@"codex"])
			[result addObject:[self agentWithIdentifier:installation.identifier title:installation.title command:installation.command]];
		return result;
	}();
	return agents;
}

+ (instancetype)antigravityAgent
{
	AgentInstallation* installation = nil;
	for(AgentInstallation* candidate in AgentInstallations.agents)
		if([candidate.identifier isEqualToString:@"antigravity"]) installation = candidate;
	NSString* path = installation.isInstalled ? installation.path : @"agy";
	NSString* quoted = [NSString stringWithFormat:@"'%@'", [path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
	AgentPaneAgent* agent = [self agentWithIdentifier:@"antigravity" title:@"Antigravity" command:[quoted stringByAppendingString:@" acp"]];
	agent.kind = AgentPaneAgentKindACP;
	return agent;
}

// Codex through the ACP adapter, in the chat view. It signs in with the
// Codex CLI's own login (codex login), so it is offered when the CLI is
// installed; npx needs Node.js.
+ (instancetype)codexAgent
{
	static AgentPaneAgent* agent = [self agentWithIdentifier:@"codex" title:@"Codex" command:@"npx -y @agentclientprotocol/codex-acp"];
	agent.kind = AgentPaneAgentKindACP;
	return agent;
}

// Claude through the ACP adapter (Claude Agent SDK), in the chat view,
// next to Claude Code in the terminal. It uses Claude Code's sign-in.
+ (instancetype)claudeACPAgent
{
	static AgentPaneAgent* agent = [self agentWithIdentifier:@"claude-acp" title:@"Claude (chat)" command:@"npx -y @agentclientprotocol/claude-agent-acp"];
	agent.kind = AgentPaneAgentKindACP;
	return agent;
}

+ (instancetype)anthropicAgent
{
	static AgentPaneAgent* agent = [self agentWithIdentifier:@"anthropic-api" title:@"Claude (API key)" command:nil];
	agent.kind = AgentPaneAgentKindAnthropic;
	return agent;
}

// Agents added in Settings → Agents. Rebuilt each time: Settings can
// change them while the pane is open.
+ (NSArray<AgentPaneAgent*>*)customAgents
{
	NSMutableArray* agents = [NSMutableArray array];
	for(NSDictionary* entry in AgentCustomAgents())
	{
		NSString* command = entry[@"command"];
		NSString* title = [entry[@"name"] length] ? entry[@"name"] : AgentCustomAgentDefaultName(command);
		AgentPaneAgent* agent = [self agentWithIdentifier:entry[@"identifier"] title:title command:[command length] ? command : nil];
		agent.kind = [entry[@"kind"] isEqual:AgentCustomAgentKindTerminal] ? AgentPaneAgentKindTerminal : AgentPaneAgentKindACP;
		agent.custom = YES;
		[agents addObject:agent];
	}
	return agents;
}

@end

static NSString* ShellQuote (NSString* string)
{
	return [NSString stringWithFormat:@"'%@'", [string stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

// Claude Code sends no notification to a terminal it does not know. A
// Notification hook (added with --settings, on top of the user's own
// settings) writes one to Claude's terminal as OSC 9 when Claude waits for
// permission or for input.
static NSString* ClaudeCommandWithNotificationHook (NSString* command)
{
	NSString* script = [NSBundle.mainBundle pathForResource:@"claude-notify" ofType:@"rb" inDirectory:@"AgentTerminal"];
	if(!script)
		return command;
	NSDictionary* hook = @{ @"type": @"command", @"command": [@"/usr/bin/ruby " stringByAppendingString:ShellQuote(script)] };
	NSDictionary* settings = @{ @"hooks": @{ @"Notification": @[ @{ @"hooks": @[ hook ] } ] } };
	NSData* json = [NSJSONSerialization dataWithJSONObject:settings options:0 error:nil];
	return [NSString stringWithFormat:@"%@ --settings %@", command, ShellQuote([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding])];
}

// The installed command-line agents, from the shared check (Settings can
// install agents and check again).
static NSSet<NSString*>* InstalledCommands ()
{
	NSMutableSet* commands = [NSMutableSet set];
	for(AgentInstallation* installation in AgentInstallations.agents)
	{
		if(installation.isInstalled)
			[commands addObject:installation.command];
	}
	return commands;
}

// =========
// = Tabs  =
// =========

// One tab: the agent it runs and, once the tab has been shown, its session.
// Every tab has its own session, two tabs on one agent included.
@interface AgentPaneTab : NSObject
@property (nonatomic) AgentPaneAgent* agent;
@property (nonatomic) NSString* command;             // what was started; an ACP session is replaced when Settings change it
@property (nonatomic) NSView* view;                  // session view, or a message when the agent cannot start
@property (nonatomic) AgentTerminalView* terminal;   // terminal agents
@property (nonatomic) AgentChatViewController* chat; // chat agents
@property (nonatomic) NSView* tabView;               // its item in the tab strip
@property (nonatomic) BOOL needsAttention;           // the agent asked for the user while the tab was in the background
@property (nonatomic, copy) NSString* attentionMessage;
@property (nonatomic, copy) NSString* resumeArguments;  // added to the terminal agent's command when it next starts
@property (nonatomic, copy) NSString* automaticTitle;   // from the session: first question, or the agent's title
@property (nonatomic, copy) NSString* customTitle;      // given by the user; wins over the rest
@property (nonatomic) BOOL agentRemoved;              // a custom agent deleted in Settings
@property (nonatomic, copy) NSString* sessionId;        // Claude Code's session, or the session a restored chat tab resumes
@property (nonatomic) NSDate* pickingSessionSince;      // Claude Code was started on its own session list
@end

@implementation AgentPaneTab
- (BOOL)hasSession
{
	return _terminal || _chat;
}

- (BOOL)isBusy
{
	return _terminal ? _terminal.isRunning : _chat.isBusy;
}

- (void)stop
{
	_automaticTitle = nil; // the next session names the tab again
	[_terminal terminate];
	[_chat shutdown];
	[_view removeFromSuperview];
	_terminal = nil;
	_chat     = nil;
	_view     = nil;
}
@end

// An item of the tab strip: a dot when the agent wants the user, a title and
// a close button.
@interface AgentPaneTabItemView : NSView <NSTextFieldDelegate>
@property (nonatomic) NSImageView* attentionDot;
@property (nonatomic) NSImageView* iconView;
@property (nonatomic) NSTextField* label;
@property (nonatomic) NSButton* closeButton;
@property (nonatomic, getter = isSelected) BOOL selected;
@property (nonatomic, copy) void(^clickHandler)(void);
@property (nonatomic, copy) NSMenu*(^menuProvider)(void); // its context menu
@property (nonatomic, copy) void(^renameHandler)(NSString* title); // after a double-click edit; empty for the automatic title
- (void)beginRenaming;
@end

@implementation AgentPaneTabItemView
- (instancetype)init
{
	if(self = [super initWithFrame:NSZeroRect])
	{
		self.wantsLayer = YES;
		self.layer.cornerRadius = 5;

		_label = [NSTextField labelWithString:@""];
		_label.font          = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
		_label.lineBreakMode = NSLineBreakByTruncatingTail;
		[_label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

		NSImage* xmark = [NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Close tab"];
		_closeButton = [NSButton buttonWithImage:[xmark imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:8 weight:NSFontWeightSemibold]] target:nil action:nil];
		_closeButton.bordered = NO;
		_closeButton.toolTip  = @"Close tab";

		NSImage* dot = [NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:@"Needs attention"];
		_attentionDot = [NSImageView imageViewWithImage:[dot imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:6 weight:NSFontWeightRegular]]];
		_attentionDot.contentTintColor = NSColor.controlAccentColor;
		_attentionDot.hidden = YES;

		_iconView = [NSImageView new];
		_iconView.contentTintColor = NSColor.secondaryLabelColor;
		[NSLayoutConstraint activateConstraints:@[
			[_iconView.widthAnchor constraintEqualToConstant:14],
			[_iconView.heightAnchor constraintEqualToConstant:14],
		]];

		NSStackView* stack = [NSStackView stackViewWithViews:@[ _attentionDot, _iconView, _label, _closeButton ]];
		stack.detachesHiddenViews = YES;
		stack.spacing    = 4;
		stack.edgeInsets = NSEdgeInsetsMake(2, 8, 2, 4);
		stack.translatesAutoresizingMaskIntoConstraints = NO;
		[self addSubview:stack];
		[NSLayoutConstraint activateConstraints:@[
			[stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
			[stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
			[stack.topAnchor constraintEqualToAnchor:self.topAnchor],
			[stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
			[self.widthAnchor constraintLessThanOrEqualToConstant:180],
		]];
	}
	return self;
}

- (BOOL)wantsUpdateLayer { return YES; }

- (void)updateLayer
{
	self.layer.backgroundColor = _selected ? NSColor.quaternaryLabelColor.CGColor : NSColor.clearColor.CGColor;
}

- (void)setSelected:(BOOL)flag
{
	_selected = flag;
	_label.textColor = flag ? NSColor.labelColor : NSColor.secondaryLabelColor;
	self.needsDisplay = YES;
}

- (void)mouseDown:(NSEvent*)anEvent
{
	if(self.clickHandler)
		self.clickHandler();
}

- (NSMenu*)menuForEvent:(NSEvent*)anEvent
{
	return self.menuProvider ? self.menuProvider() : nil;
}

// ============
// = Renaming =
// ============

- (void)mouseUp:(NSEvent*)anEvent
{
	if(anEvent.clickCount == 2)
		[self beginRenaming];
}

- (void)beginRenaming
{
	if(_label.editable)
		return;
	_label.editable        = YES;
	_label.selectable      = YES;
	_label.bezeled         = NO;
	_label.drawsBackground = YES;
	_label.backgroundColor = NSColor.textBackgroundColor;
	_label.textColor       = NSColor.labelColor;
	_label.delegate        = self;
	_label.lineBreakMode   = NSLineBreakByClipping;
	[self.window makeFirstResponder:_label];
	[_label.currentEditor selectAll:nil];
}

- (void)endRenamingAndKeep:(BOOL)keep
{
	if(!_label.editable)
		return;
	NSString* title = [_label.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	_label.editable        = NO;
	_label.selectable      = NO;
	_label.drawsBackground = NO;
	_label.lineBreakMode   = NSLineBreakByTruncatingTail;
	_label.textColor       = _selected ? NSColor.labelColor : NSColor.secondaryLabelColor;
	if(self.window.firstResponder == _label.currentEditor)
		[self.window makeFirstResponder:nil];
	if(self.renameHandler)
		self.renameHandler(keep ? title : nil); // nil: put back the current title
}

- (BOOL)control:(NSControl*)control textView:(NSTextView*)textView doCommandBySelector:(SEL)selector
{
	if(selector == @selector(cancelOperation:))
		return [self endRenamingAndKeep:NO], YES;
	if(selector == @selector(insertNewline:))
		return [self endRenamingAndKeep:YES], YES;
	return NO;
}

- (void)controlTextDidEndEditing:(NSNotification*)aNotification
{
	[self endRenamingAndKeep:YES];
}
@end

// The tabs scroll sideways when they do not fit; a mouse wheel, which only
// scrolls vertically, scrolls them too.
@interface AgentPaneTabScrollView : NSScrollView
@end

@implementation AgentPaneTabScrollView
- (void)scrollWheel:(NSEvent*)anEvent
{
	if(anEvent.scrollingDeltaX == 0 && anEvent.scrollingDeltaY != 0)
	{
		NSClipView* clip = self.contentView;
		CGFloat scale = anEvent.hasPreciseScrollingDeltas ? 1 : 10;
		NSPoint origin = clip.bounds.origin;
		origin.x -= anEvent.scrollingDeltaY * scale;
		origin.x = MAX(0, MIN(origin.x, NSWidth(self.documentView.frame) - NSWidth(clip.bounds)));
		[clip scrollToPoint:origin];
		[self reflectScrolledClipView:clip];
		return;
	}
	[super scrollWheel:anEvent];
}
@end

// ========
// = Pane =
// ========

@interface AgentPaneController ()
{
	AgentEditorContext* _context;
	NSStackView* _tabStrip;
	NSScrollView* _tabScrollView;
	NSButton* _scrollLeftButton;
	NSButton* _scrollRightButton;
	NSView* _body;
	NSMutableArray<AgentPaneTab*>* _tabs;
	AgentPaneTab* _selectedTab;
	NSSet<NSString*>* _installed;
	BOOL _wantsFocus;
	AgentSelection* _pendingSelection; // sent once the tabs exist
	NSArray* _customAgentDefinitions;  // as last applied to the tabs
	NSButton* _historyButton;
}
@end

@implementation AgentPaneController
- (instancetype)initWithContext:(AgentEditorContext*)context
{
	if(self = [super initWithNibName:nil bundle:nil])
	{
		_context = context;
		_tabs    = [NSMutableArray array];
	}
	return self;
}

- (void)loadView
{
	_tabStrip = [NSStackView new];
	_tabStrip.spacing = 2;
	_tabStrip.translatesAutoresizingMaskIntoConstraints = NO;

	// The tabs scroll; + and the arrows stay put. The scroll view is as wide
	// as the tabs until the row runs out of room.
	_tabScrollView = [AgentPaneTabScrollView new];
	_tabScrollView.drawsBackground       = NO;
	_tabScrollView.hasHorizontalScroller = NO;
	_tabScrollView.hasVerticalScroller   = NO;
	_tabScrollView.verticalScrollElasticity = NSScrollElasticityNone;
	_tabScrollView.documentView = _tabStrip;
	NSClipView* clip = _tabScrollView.contentView;
	[NSLayoutConstraint activateConstraints:@[
		[_tabStrip.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor],
		[_tabStrip.topAnchor constraintEqualToAnchor:clip.topAnchor],
		[_tabStrip.bottomAnchor constraintEqualToAnchor:clip.bottomAnchor],
	]];
	NSLayoutConstraint* fitTabs = [_tabScrollView.widthAnchor constraintEqualToAnchor:_tabStrip.widthAnchor];
	fitTabs.priority = NSLayoutPriorityDefaultLow - 1;
	fitTabs.active = YES;
	[_tabScrollView.widthAnchor constraintLessThanOrEqualToAnchor:_tabStrip.widthAnchor].active = YES;
	[_tabScrollView setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow - 2 forOrientation:NSLayoutConstraintOrientationHorizontal];
	[_tabScrollView.heightAnchor constraintEqualToConstant:OakScaledUIMetric(23)].active = YES;
	clip.postsBoundsChangedNotifications = YES;
	_tabScrollView.postsFrameChangedNotifications = YES;
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tabScrollDidChange:) name:NSViewBoundsDidChangeNotification object:clip];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tabScrollDidChange:) name:NSViewFrameDidChangeNotification object:_tabScrollView];
	_tabStrip.postsFrameChangedNotifications = YES; // tabs added, closed or renamed
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tabScrollDidChange:) name:NSViewFrameDidChangeNotification object:_tabStrip];

	NSImageSymbolConfiguration* arrowConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:10 weight:NSFontWeightSemibold];
	_scrollLeftButton = [NSButton buttonWithImage:[[NSImage imageWithSystemSymbolName:@"chevron.left" accessibilityDescription:@"Scroll tabs left"] imageWithSymbolConfiguration:arrowConfiguration] target:self action:@selector(scrollTabsLeft:)];
	_scrollRightButton = [NSButton buttonWithImage:[[NSImage imageWithSystemSymbolName:@"chevron.right" accessibilityDescription:@"Scroll tabs right"] imageWithSymbolConfiguration:arrowConfiguration] target:self action:@selector(scrollTabsRight:)];
	for(NSButton* button in @[ _scrollLeftButton, _scrollRightButton ])
	{
		button.bordered = NO;
		button.hidden   = YES;
	}

	NSButton* newTabButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"plus" accessibilityDescription:@"New tab"] target:self action:@selector(showNewTabMenu:)];
	newTabButton.bordered = NO;
	newTabButton.toolTip  = @"New tab";

	NSButton* closeButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"sidebar.right" accessibilityDescription:@"Hide agent pane"] target:self action:@selector(close:)];
	closeButton.bordered = NO;
	closeButton.toolTip  = @"Hide the agent pane (⌃⌘A)";

	NSView* spacer = [NSView new];
	[spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSStackView* tabRow = [NSStackView stackViewWithViews:@[ _tabScrollView, newTabButton, spacer, _scrollLeftButton, _scrollRightButton, closeButton ]];
	tabRow.edgeInsets = NSEdgeInsetsMake(0, 6, 0, 8);
	tabRow.detachesHiddenViews = YES;
	[tabRow setCustomSpacing:0 afterView:_scrollLeftButton];
	// As tall as the file browser's header: 15 pt with 4 pt above and below.
	[tabRow.heightAnchor constraintEqualToConstant:OakScaledUIMetric(23)].active = YES;

	NSBox* separator = [NSBox new];
	separator.boxType = NSBoxSeparator;

	_body = [NSView new];
	_body.translatesAutoresizingMaskIntoConstraints = NO;

	// Over the session, top right: earlier sessions of the tab's agent.
	_historyButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"clock.arrow.circlepath" accessibilityDescription:@"Previous sessions"] target:self action:@selector(showHistoryMenu:)];
	_historyButton.bezelStyle = NSBezelStyleAccessoryBarAction;
	_historyButton.toolTip    = @"Resume a previous session in this tab";
	_historyButton.hidden     = YES;
	_historyButton.translatesAutoresizingMaskIntoConstraints = NO;

	NSView* bodyArea = [NSView new];
	[bodyArea addSubview:_body];
	[bodyArea addSubview:_historyButton];
	[NSLayoutConstraint activateConstraints:@[
		[_body.leadingAnchor constraintEqualToAnchor:bodyArea.leadingAnchor],
		[_body.trailingAnchor constraintEqualToAnchor:bodyArea.trailingAnchor],
		[_body.topAnchor constraintEqualToAnchor:bodyArea.topAnchor],
		[_body.bottomAnchor constraintEqualToAnchor:bodyArea.bottomAnchor],
		[_historyButton.topAnchor constraintEqualToAnchor:bodyArea.topAnchor constant:6],
		[_historyButton.trailingAnchor constraintEqualToAnchor:bodyArea.trailingAnchor constant:-14],
	]];

	NSStackView* stack = [NSStackView stackViewWithViews:@[ tabRow, separator, bodyArea ]];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.spacing     = 0;
	for(NSView* view in @[ tabRow, separator, bodyArea ])
		[view.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
	[bodyArea setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];
	[bodyArea setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];

	self.view = stack;

	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(installationsDidChange:) name:AgentInstallationsDidChangeNotification object:nil];
	_customAgentDefinitions = AgentCustomAgents();
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(userDefaultsDidChange:) name:NSUserDefaultsDidChangeNotification object:nil];
	[AgentInstallations checkWithCompletion:^{
		_installed = InstalledCommands();
		if(!_tabs.count)
			[self restoreTabs];
		[self sendPendingSelection];
	}];
}

- (void)installationsDidChange:(NSNotification*)aNotification
{
	if(!_installed)
		return; // the first check completes through checkWithCompletion:
	_installed = InstalledCommands();
}

- (void)dealloc
{
	[NSNotificationCenter.defaultCenter removeObserver:self];
}

- (NSArray<AgentPaneAgent*>*)allAgents
{
	return [[AgentPaneAgent.terminalAgents arrayByAddingObjectsFromArray:@[ AgentPaneAgent.claudeACPAgent, AgentPaneAgent.antigravityAgent, AgentPaneAgent.codexAgent, AgentPaneAgent.anthropicAgent ]] arrayByAddingObjectsFromArray:AgentPaneAgent.customAgents];
}

- (AgentPaneAgent*)agentWithIdentifier:(NSString*)identifier
{
	for(AgentPaneAgent* agent in [self allAgents])
	{
		if([agent.identifier isEqualToString:identifier])
			return agent;
	}
	return nil;
}

- (BOOL)isAvailable:(AgentPaneAgent*)agent
{
	switch(agent.kind)
	{
		case AgentPaneAgentKindTerminal:  return agent.isCustom ? agent.command.length != 0 : [_installed containsObject:agent.command];
		case AgentPaneAgentKindAnthropic: return YES; // asks for a key when there is none
		case AgentPaneAgentKindACP:
			if([agent.identifier isEqualToString:@"antigravity"])
				return [InstalledCommands() containsObject:@"agy"];
			if([agent.identifier isEqualToString:@"codex"])
				return [InstalledCommands() containsObject:@"codex"] && AgentInstallations.nodeInstalled;
			if([agent.identifier isEqualToString:@"claude-acp"])
				return [InstalledCommands() containsObject:@"claude"] && AgentInstallations.nodeInstalled;
			return agent.command.length != 0;
	}
	return NO;
}

// The last agent used anywhere, else the first installed command-line agent.
- (AgentPaneAgent*)defaultAgent
{
	AgentPaneAgent* agent = [self agentWithIdentifier:[NSUserDefaults.standardUserDefaults stringForKey:kUserDefaultsAgentPaneAgentKey]];
	if(agent && [self isAvailable:agent])
		return agent;
	for(AgentPaneAgent* candidate in [AgentPaneAgent.terminalAgents arrayByAddingObjectsFromArray:@[ AgentPaneAgent.antigravityAgent, AgentPaneAgent.codexAgent ]])
	{
		if([self isAvailable:candidate])
			return candidate;
	}
	return nil;
}

// ==================
// = Restored state =
// ==================

- (NSArray<NSString*>*)tabAgentIdentifiers
{
	return [_tabs valueForKeyPath:@"agent.identifier"];
}

- (NSArray<NSDictionary*>*)tabStates
{
	NSMutableArray* states = [NSMutableArray array];
	for(AgentPaneTab* tab in _tabs)
	{
		NSMutableDictionary* state = [NSMutableDictionary dictionary];
		state[@"title"]          = tab.customTitle;
		state[@"automaticTitle"] = tab.automaticTitle;
		state[@"session"]        = tab.chat.currentSessionId ?: [self claudeSessionOfTab:tab]; // a restored tab not shown yet still has the one to resume
		[states addObject:state];
	}
	return states;
}

// After Claude Code's own session list, the session picked is the one of
// the project's sessions written to since then, the most recent.
- (NSString*)claudeSessionOfTab:(AgentPaneTab*)tab
{
	if(tab.pickingSessionSince && tab.terminal)
	{
		NSString* directory = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
		AgentPreviousSession* latest = AgentClaudeCodeSessions(directory, AgentClaudeDirectory(), 1).firstObject;
		if(!latest)
			latest = AgentClaudeCodeSessions(directory.stringByResolvingSymlinksInPath, AgentClaudeDirectory(), 1).firstObject;
		if(latest && [latest.date compare:tab.pickingSessionSince] == NSOrderedDescending)
			tab.sessionId = latest.identifier;
	}
	return tab.sessionId;
}

- (NSInteger)selectedTabIndex
{
	return _selectedTab ? [_tabs indexOfObject:_selectedTab] : 0;
}

// Restored tabs only start their agent when first shown.
- (void)restoreTabs
{
	// Tabs whose agent is gone are skipped, so the saved index of the
	// selected tab is matched while restoring, not counted afterwards.
	__block AgentPaneTab* selected = nil;
	[self.restoredTabAgentIdentifiers enumerateObjectsUsingBlock:^(NSString* identifier, NSUInteger index, BOOL* stop){
		AgentPaneAgent* agent = [self agentWithIdentifier:identifier];
		if(!agent || ![self isAvailable:agent])
			return;
		AgentPaneTab* tab = [self addTabForAgent:agent select:NO];
		if((NSInteger)index <= self.restoredSelectedTabIndex)
			selected = tab; // the saved one, or the nearest before it
		NSDictionary* state = index < self.restoredTabStates.count && [self.restoredTabStates[index] isKindOfClass:[NSDictionary class]] ? self.restoredTabStates[index] : nil;
		tab.customTitle    = [state[@"title"] isKindOfClass:[NSString class]] ? state[@"title"] : nil;
		tab.automaticTitle = [state[@"automaticTitle"] isKindOfClass:[NSString class]] ? state[@"automaticTitle"] : nil;
		tab.sessionId      = [state[@"session"] isKindOfClass:[NSString class]] && ([agent.identifier isEqualToString:@"claude"] ? AgentIsClaudeSessionIdentifier(state[@"session"]) : YES) ? state[@"session"] : nil;
	}];
	[self updateTabTitles];
	if(!_tabs.count)
	{
		if(AgentPaneAgent* agent = [self defaultAgent])
			[self addTabForAgent:agent select:NO];
	}

	if(_tabs.count)
		[self selectTab:selected ?: _tabs.firstObject];
	else
		[self showView:[self placeholderView]];
}

- (void)notifyStateChange
{
	if(self.stateChangeHandler)
		self.stateChangeHandler();
}

// ========
// = Tabs =
// ========

- (AgentPaneTab*)addTabForAgent:(AgentPaneAgent*)agent select:(BOOL)select
{
	AgentPaneTab* tab = [AgentPaneTab new];
	tab.agent = agent;

	AgentPaneTabItemView* item = [AgentPaneTabItemView new];
	__weak AgentPaneController* weakSelf = self;
	__weak AgentPaneTab* weakTab = tab;
	item.clickHandler = ^{
		if(AgentPaneTab* strongTab = weakTab)
			[weakSelf selectTab:strongTab];
	};
	item.menuProvider = ^NSMenu*{
		AgentPaneTab* strongTab = weakTab;
		return strongTab ? [weakSelf menuForTab:strongTab] : nil;
	};
	item.renameHandler = ^(NSString* title){
		AgentPaneTab* strongTab = weakTab;
		if(!strongTab)
			return;
		if(title)
			strongTab.customTitle = title.length ? title : nil; // empty: back to the automatic title
		[weakSelf updateTabTitles];
		[weakSelf focusAgent];
	};
	item.closeButton.target = self;
	item.closeButton.action = @selector(closeTabFromButton:);
	tab.tabView = item;

	[_tabs addObject:tab];
	[_tabStrip addArrangedSubview:item];
	[self updateTabTitles];
	if(select)
		[self selectTab:tab];
	return tab;
}

// Tabs on the same agent are numbered: Claude Code, Claude Code 2, ...
- (void)updateTabTitles
{
	NSCountedSet* seen = [NSCountedSet set];
	for(AgentPaneTab* tab in _tabs)
	{
		[seen addObject:tab.agent.identifier];
		NSUInteger count = [seen countForObject:tab.agent.identifier];
		AgentPaneTabItemView* item = (AgentPaneTabItemView*)tab.tabView;
		NSString* agentTitle = count > 1 ? [NSString stringWithFormat:@"%@ %lu", tab.agent.title, count] : tab.agent.title;
		NSString* title = tab.customTitle.length ? tab.customTitle : (tab.automaticTitle.length ? tab.automaticTitle : agentTitle);
		if(!item.label.editable)
			item.label.stringValue = title;
		NSString* toolTip = [title isEqualToString:agentTitle] ? title : [NSString stringWithFormat:@"%@ (%@)", title, tab.agent.title];
		item.toolTip  = tab.needsAttention && tab.attentionMessage.length ? [NSString stringWithFormat:@"%@ — %@", toolTip, tab.attentionMessage] : toolTip;
		item.selected = tab == _selectedTab;
		item.attentionDot.hidden = !tab.needsAttention;
		item.iconView.image      = [tab.agent iconOfSize:14];
	}
}

- (void)selectTab:(AgentPaneTab*)tab
{
	BOOL hadFocus = [self focusIsInPane];
	_selectedTab = tab;
	tab.needsAttention   = NO;
	tab.attentionMessage = nil;
	if(tab)
		[NSUserDefaults.standardUserDefaults setObject:tab.agent.identifier forKey:kUserDefaultsAgentPaneAgentKey];

	if(tab.agent.isCustom) // Settings may have changed it
	{
		if(AgentPaneAgent* current = [self agentWithIdentifier:tab.agent.identifier])
		{
			BOOL kindChanged = (tab.terminal && current.kind != AgentPaneAgentKindTerminal) || (tab.chat && current.kind != AgentPaneAgentKindACP);
			tab.agent = current;
			if(kindChanged)
				[tab stop];
		}
		else if(!tab.agentRemoved)
		{
			tab.agentRemoved = YES;
			[tab stop];
		}
	}
	if(tab && tab.command && ![tab.command isEqualToString:tab.agent.command ?: @""])
		[tab stop]; // the command changed in Settings
	if(tab && !tab.hasSession)
		[self startSessionForTab:tab];

	[self showView:tab ? tab.view : [self placeholderView]];
	[self updateTabTitles];
	[self updateHistoryButton];
	if(tab)
		[self scrollTabVisible:tab];
	[self notifyStateChange];
	if(hadFocus || _wantsFocus || self.view.window.firstResponder == self.view.window)
		[self focusAgent];
}

- (void)startSessionForTab:(AgentPaneTab*)tab
{
	AgentPaneAgent* agent = tab.agent;
	[tab.view removeFromSuperview];
	tab.command = agent.command ?: @"";

	if(tab.agentRemoved)
	{
		tab.command = nil;
		tab.view    = [self messageViewWithText:[NSString stringWithFormat:@"%@ was removed in Settings → Agents.", agent.title] buttonTitle:@"Close Tab" action:@selector(closeSelectedTab:)];
	}
	else if(agent.kind != AgentPaneAgentKindAnthropic && !agent.command.length)
	{
		// A custom agent whose command was emptied in Settings: nothing to run.
		tab.command = nil;
		tab.view    = [self messageViewWithText:[NSString stringWithFormat:@"%@ has no command. Set one in Settings → Agents.", agent.title] buttonTitle:@"Open Settings" action:@selector(openSettings:)];
	}
	else if(agent.kind == AgentPaneAgentKindTerminal)
	{
		NSString* directory = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
		NSString* identifier = agent.identifier;
		__weak AgentPaneController* weakSelf = self;
		NSString* arguments = tab.resumeArguments;
		tab.resumeArguments = nil;
		if([identifier isEqualToString:@"claude"])
		{
			// TextMate picks the session id of a new session, so the tab can
			// resume it when the project is opened again.
			if(arguments)
			{
				NSString* picked = [arguments hasPrefix:@"--resume '"] ? [[arguments substringFromIndex:10] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"'"]] : nil;
				tab.sessionId = AgentIsClaudeSessionIdentifier(picked) ? picked : nil;
				// A bare --resume lets the user pick in Claude Code: the session
				// is found later as the one that changes (see claudeSessionOfTab:).
				tab.pickingSessionSince = tab.sessionId ? nil : NSDate.date;
			}
			else if(AgentClaudeCodeSessionExists(directory, AgentClaudeDirectory(), [self claudeSessionOfTab:tab]))
			{
				tab.pickingSessionSince = nil;
				arguments = [@"--resume " stringByAppendingString:ShellQuote(tab.sessionId)];
			}
			else
			{
				tab.pickingSessionSince = nil;
				tab.sessionId = NSUUID.UUID.UUIDString.lowercaseString;
				arguments = [@"--session-id " stringByAppendingString:ShellQuote(tab.sessionId)];
			}
		}
		NSString* command = arguments.length ? [NSString stringWithFormat:@"%@ %@", agent.command, arguments] : agent.command;
		if([identifier isEqualToString:@"claude"])
			command = ClaudeCommandWithNotificationHook(command);
		tab.terminal = [[AgentTerminalView alloc] initWithCommand:command directory:directory environmentProvider:^NSDictionary*{
			AgentPaneController* strongSelf = weakSelf;
			return strongSelf.environmentProvider ? strongSelf.environmentProvider(identifier) : @{ };
		}];
		tab.terminal.displayName      = agent.command;
		tab.terminal.attentionHandler = [self attentionHandlerForTab:tab];
		if([identifier isEqualToString:@"claude"])
		{
			__weak AgentPaneTab* weakTab = tab;
			tab.terminal.titleHandler = ^(NSString* title){
				[weakSelf tab:weakTab setAutomaticTitle:ClaudeCodeSessionTitle(title)];
			};
		}
		tab.view     = tab.terminal;
	}
	else if(agent.kind == AgentPaneAgentKindAnthropic && !AgentKeychainAnthropicAPIKey() && !NSProcessInfo.processInfo.environment[@"ANTHROPIC_API_KEY"].length)
	{
		tab.command = nil;
		tab.view    = [self missingKeyView]; // retried when the pane reappears
	}
	else
	{
		id <AgentSession> session = agent.kind == AgentPaneAgentKindAnthropic ? [[AnthropicAgent alloc] initWithContext:_context] : [[AcpClient alloc] initWithCommand:agent.command context:_context];
		tab.chat = [[AgentChatViewController alloc] initWithSession:session context:_context];
		tab.chat.attentionHandler = [self attentionHandlerForTab:tab];
		__weak AgentPaneController* weakSelf = self;
		__weak AgentPaneTab* weakTab = tab;
		tab.chat.titleHandler = ^(NSString* title, BOOL fromAgent){
			AgentPaneTab* strongTab = weakTab;
			if(strongTab && (fromAgent || !strongTab.automaticTitle.length))
				[weakSelf tab:strongTab setAutomaticTitle:title];
		};
		tab.view = tab.chat.view;
		if(agent.kind == AgentPaneAgentKindACP)
			[(AcpClient*)session start]; // load session configuration before the first prompt
		if(tab.sessionId) // restored with the session it had
			[tab.chat resumeSessionWhenReady:@{ @"sessionId": tab.sessionId, @"title": tab.automaticTitle ?: tab.customTitle ?: @"Previous session" }];
		tab.sessionId = nil;
	}
}

// A tab in the background gets a dot until it is shown; when TextMate is in
// the background the Dock icon bounces once.
- (void(^)(NSString*))attentionHandlerForTab:(AgentPaneTab*)tab
{
	__weak AgentPaneController* weakSelf = self;
	__weak AgentPaneTab* weakTab = tab;
	return ^(NSString* message){
		if(AgentPaneTab* strongTab = weakTab)
			[weakSelf tabs:@[ strongTab ] needAttention:message];
	};
}

- (void)agent:(NSString*)agentIdentifier needsAttention:(NSString*)message
{
	NSMutableArray* tabs = [NSMutableArray array];
	for(AgentPaneTab* tab in _tabs)
	{
		if([tab.agent.identifier isEqualToString:agentIdentifier] && tab.terminal.isRunning)
			[tabs addObject:tab];
	}
	if(tabs.count)
		[self tabs:tabs needAttention:message];
}

- (void)tabs:(NSArray<AgentPaneTab*>*)tabs needAttention:(NSString*)message
{
	BOOL changed = NO;
	for(AgentPaneTab* tab in tabs)
	{
		if(tab == _selectedTab || ![_tabs containsObject:tab])
			continue;
		tab.needsAttention   = YES;
		tab.attentionMessage = message;
		changed = YES;
	}
	if(changed)
		[self updateTabTitles];
	if(!NSApp.isActive)
		[NSApp requestUserAttention:NSInformationalRequest];
}

- (void)closeTabFromButton:(NSButton*)sender
{
	for(AgentPaneTab* tab in _tabs)
	{
		if([sender isDescendantOf:tab.tabView])
			return [self closeTab:tab];
	}
}

// Closes at once, a working agent included: its session stays in the
// agent's history (the clock button resumes it).
- (void)closeTab:(AgentPaneTab*)tab
{
	NSUInteger index = [_tabs indexOfObject:tab];
	[tab stop];
	[tab.tabView removeFromSuperview];
	[_tabs removeObject:tab];
	if(_selectedTab == tab)
	{
		_selectedTab = nil;
		if(_tabs.count)
			[self selectTab:_tabs[MIN(index, _tabs.count - 1)]];
	}
	[self updateTabTitles];
	if(!_tabs.count)
	{
		[self showView:nil];
		[self notifyStateChange];
		[self close:self]; // the last tab takes the pane with it
	}
	else
	{
		[self notifyStateChange];
	}
}

- (void)showNewTabMenu:(NSButton*)sender
{
	NSMenu* menu = [NSMenu new];
	menu.autoenablesItems = NO;
	[self addAgentItemsToMenu:menu action:@selector(newTabFromMenuItem:)];
	[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
}

- (void)newTabFromMenuItem:(NSMenuItem*)sender
{
	_wantsFocus = YES;
	[self addTabForAgent:sender.representedObject select:YES];
}

// =================
// = Tab scrolling =
// =================

- (void)tabScrollDidChange:(NSNotification*)aNotification
{
	[self updateTabScrollButtons];
}

- (void)updateTabScrollButtons
{
	NSRect visible = _tabScrollView.contentView.bounds;
	CGFloat contentWidth = NSWidth(_tabStrip.frame);
	BOOL overflows = contentWidth > NSWidth(visible) + 1;
	_scrollLeftButton.hidden  = !overflows;
	_scrollRightButton.hidden = !overflows;
	_scrollLeftButton.enabled  = NSMinX(visible) > 1;
	_scrollRightButton.enabled = NSMaxX(visible) < contentWidth - 1;
}

- (void)scrollTabsToX:(CGFloat)x
{
	NSClipView* clip = _tabScrollView.contentView;
	x = MAX(0, MIN(x, NSWidth(_tabStrip.frame) - NSWidth(clip.bounds)));
	[NSAnimationContext runAnimationGroup:^(NSAnimationContext* context){
		context.duration = 0.15;
		[clip.animator setBoundsOrigin:NSMakePoint(x, 0)];
	} completionHandler:^{
		[_tabScrollView reflectScrolledClipView:clip];
		[self updateTabScrollButtons];
	}];
}

// The arrows bring the next tab that is partly or wholly hidden into view.
- (void)scrollTabsLeft:(id)sender
{
	NSRect visible = _tabScrollView.contentView.bounds;
	CGFloat x = 0;
	for(AgentPaneTab* tab in _tabs)
	{
		if(NSMinX(tab.tabView.frame) < NSMinX(visible) - 1)
			x = NSMinX(tab.tabView.frame);
	}
	[self scrollTabsToX:x];
}

- (void)scrollTabsRight:(id)sender
{
	NSRect visible = _tabScrollView.contentView.bounds;
	for(AgentPaneTab* tab in _tabs)
	{
		if(NSMaxX(tab.tabView.frame) > NSMaxX(visible) + 1)
			return [self scrollTabsToX:NSMaxX(tab.tabView.frame) - NSWidth(visible)];
	}
}

- (void)scrollTabVisible:(AgentPaneTab*)tab
{
	[self.view layoutSubtreeIfNeeded];
	NSRect frame = tab.tabView.frame, visible = _tabScrollView.contentView.bounds;
	if(NSMinX(frame) < NSMinX(visible))
		[self scrollTabsToX:NSMinX(frame)];
	else if(NSMaxX(frame) > NSMaxX(visible))
		[self scrollTabsToX:NSMaxX(frame) - NSWidth(visible)];
	else
		[self updateTabScrollButtons];
}

// =================
// = Custom agents =
// =================

// Settings saves as the user types: changes are applied once typing pauses,
// so an agent is not restarted on each keystroke.
- (void)userDefaultsDidChange:(NSNotification*)aNotification
{
	if([AgentCustomAgents() isEqualToArray:_customAgentDefinitions])
		return;
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(applyCustomAgentChanges) object:nil];
	[self performSelector:@selector(applyCustomAgentChanges) withObject:nil afterDelay:1];
}

- (void)applyCustomAgentChanges
{
	_customAgentDefinitions = AgentCustomAgents();
	for(AgentPaneTab* tab in _tabs)
	{
		if(!tab.agent.isCustom || tab == _selectedTab)
			continue;
		if(AgentPaneAgent* current = [self agentWithIdentifier:tab.agent.identifier])
			tab.agent = current; // the session follows when the tab is shown
		else if(!tab.agentRemoved)
		{
			tab.agentRemoved = YES;
			[tab stop];
		}
	}
	if(_selectedTab.agent.isCustom)
	{
		AgentPaneTab* tab = _selectedTab;
		_selectedTab = nil;
		[self selectTab:tab]; // applies a new command, kind or removal
	}
	[self updateTabTitles];
}

// ==========
// = Titles =
// ==========

// Claude Code titles its terminal with its session's title, after a status
// glyph (a spinner while it works): "✳ Commande ls en bash".
static NSString* ClaudeCodeSessionTitle (NSString* terminalTitle)
{
	NSRange start = [terminalTitle rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet];
	if(start.location == NSNotFound)
		return nil;
	NSString* title = [[terminalTitle substringFromIndex:start.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
	return [title caseInsensitiveCompare:@"Claude Code"] == NSOrderedSame || [title caseInsensitiveCompare:@"claude"] == NSOrderedSame ? nil : title;
}

- (void)tab:(AgentPaneTab*)tab setAutomaticTitle:(NSString*)title
{
	if(!tab || [title isEqualToString:tab.automaticTitle] || (!title.length && !tab.automaticTitle.length))
		return;
	tab.automaticTitle = title.length ? title : nil;
	[self updateTabTitles];
}

// ===========
// = History =
// ===========

// Claude Code and Gemini CLI start again with their resume option; chat
// agents resume through ACP. The Anthropic API chat keeps no history.
- (BOOL)canShowHistoryForTab:(AgentPaneTab*)tab
{
	if(!tab.hasSession)
		return NO;
	if(tab.terminal)
		return [tab.agent.identifier isEqualToString:@"claude"] || [tab.agent.identifier isEqualToString:@"gemini"];
	return tab.chat.canResumeSessions;
}

- (void)updateHistoryButton
{
	_historyButton.hidden = ![self canShowHistoryForTab:_selectedTab]; // not for an agent without history
}

static NSString* RelativeDate (NSDate* date)
{
	static NSRelativeDateTimeFormatter* formatter = [NSRelativeDateTimeFormatter new];
	return [formatter localizedStringForDate:date relativeToDate:NSDate.date];
}

// A session item: the title, then the date dimmed.
static NSMenuItem* SessionItem (NSString* title, NSDate* date, SEL action, id target, id representedObject)
{
	NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
	item.target = target;
	item.representedObject = representedObject;
	if(date)
	{
		NSFont* font = [NSFont menuFontOfSize:0];
		NSMutableAttributedString* attributed = [[NSMutableAttributedString alloc] initWithString:title attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.labelColor }];
		[attributed appendAttributedString:[[NSAttributedString alloc] initWithString:[@"  " stringByAppendingString:RelativeDate(date)] attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.secondaryLabelColor }]];
		item.attributedTitle = attributed;
	}
	return item;
}

- (void)showHistoryMenu:(NSButton*)sender
{
	AgentPaneTab* tab = _selectedTab;
	if(![self canShowHistoryForTab:tab])
		return NSBeep();

	NSMenu* menu = [NSMenu new];
	menu.autoenablesItems = NO;
	[menu addItem:[NSMenuItem sectionHeaderWithTitle:[NSString stringWithFormat:@"%@ Sessions", tab.agent.title]]];
	if([tab.agent.identifier isEqualToString:@"claude"])
	{
		NSString* directory = _context.workspaceFolders.firstObject ?: NSHomeDirectory();
		NSArray<AgentPreviousSession*>* sessions = AgentClaudeCodeSessions(directory, AgentClaudeDirectory(), 15);
		if(!sessions.count) // Claude names the folder after the resolved path
			sessions = AgentClaudeCodeSessions(directory.stringByResolvingSymlinksInPath, AgentClaudeDirectory(), 15);
		for(AgentPreviousSession* session in sessions)
			[menu addItem:SessionItem(session.title, session.date, @selector(resumeTerminalSession:), self, @[ tab, [@"--resume " stringByAppendingString:ShellQuote(session.identifier)] ])];
		[menu addItem:NSMenuItem.separatorItem];
		[menu addItem:SessionItem(@"Show All Sessions…", nil, @selector(resumeTerminalSession:), self, @[ tab, @"--resume" ])];
	}
	else if([tab.agent.identifier isEqualToString:@"gemini"])
	{
		[menu addItem:SessionItem(@"Resume Latest Session", nil, @selector(resumeTerminalSession:), self, @[ tab, @"--resume latest" ])];
	}
	else
	{
		static NSISO8601DateFormatter* parser = [NSISO8601DateFormatter new];
		for(NSDictionary* session in tab.chat.previousSessions)
		{
			NSString* sessionId = session[@"sessionId"];
			NSString* title = [session[@"title"] isKindOfClass:[NSString class]] && [session[@"title"] length] ? session[@"title"] : [sessionId substringToIndex:MIN(sessionId.length, 16)];
			NSDate* date = [session[@"updatedAt"] isKindOfClass:[NSString class]] ? [parser dateFromString:session[@"updatedAt"]] : nil;
			[menu addItem:SessionItem(title, date, @selector(resumeChatSession:), self, @[ tab, session ])];
		}
	}
	if(menu.numberOfItems == 1)
	{
		NSMenuItem* none = [menu addItemWithTitle:@"No previous sessions" action:nil keyEquivalent:@""];
		none.enabled = NO;
	}
	[menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
}

// The agent starts again in the same tab; the session it leaves stays in
// its history.
- (void)resumeTerminalSession:(NSMenuItem*)sender
{
	AgentPaneTab* tab = sender.representedObject[0];
	if(![_tabs containsObject:tab])
		return;
	[tab stop];
	tab.command         = nil;
	tab.resumeArguments = sender.representedObject[1];
	_selectedTab = nil;
	_wantsFocus  = YES;
	[self selectTab:tab];
}

- (void)resumeChatSession:(NSMenuItem*)sender
{
	AgentPaneTab* tab = sender.representedObject[0];
	if([_tabs containsObject:tab])
		[tab.chat resumePreviousSession:sender.representedObject[1]];
}

// Right-click on a tab. To use another agent, open a tab with +.
- (NSMenu*)menuForTab:(AgentPaneTab*)tab
{
	NSMenu* menu = [NSMenu new];
	menu.autoenablesItems = NO;
	NSMenuItem* restart = [menu addItemWithTitle:[NSString stringWithFormat:@"Restart %@", tab.agent.title] action:@selector(restartTabFromMenuItem:) keyEquivalent:@""];
	restart.target            = self;
	restart.representedObject = tab;
	restart.enabled           = tab.hasSession;
	NSMenuItem* rename = [menu addItemWithTitle:@"Rename Tab\u2026" action:@selector(renameTabFromMenuItem:) keyEquivalent:@""];
	rename.target            = self;
	rename.representedObject = tab;
	NSMenuItem* close = [menu addItemWithTitle:@"Close Tab" action:@selector(closeTabFromMenuItem:) keyEquivalent:@""];
	close.target            = self;
	close.representedObject = tab;
	return menu;
}

- (void)restartTabFromMenuItem:(NSMenuItem*)sender
{
	[self restartTab:sender.representedObject];
}

- (void)renameTabFromMenuItem:(NSMenuItem*)sender
{
	AgentPaneTab* tab = sender.representedObject;
	[(AgentPaneTabItemView*)tab.tabView beginRenaming];
}

- (void)closeSelectedTab:(id)sender
{
	if(_selectedTab)
		[self closeTab:_selectedTab];
}

- (void)closeTabFromMenuItem:(NSMenuItem*)sender
{
	[self closeTab:sender.representedObject];
}

- (void)restartTab:(AgentPaneTab*)tab
{
	if(!tab || ![_tabs containsObject:tab])
		return;

	void(^restart)(void) = ^{
		[tab stop];
		tab.command   = nil;
		tab.sessionId = nil; // a new session, not the one it had
		_selectedTab = nil;
		[self selectTab:tab];
	};
	if(!tab.isBusy && !tab.chat)
		return restart();

	NSAlert* alert = [NSAlert new];
	alert.messageText     = [NSString stringWithFormat:@"Restart %@ in this tab?", tab.agent.title];
	alert.informativeText = tab.chat ? @"The conversation is cleared." : @"The agent is stopped and started again.";
	[alert addButtonWithTitle:@"Restart"];
	[alert addButtonWithTitle:@"Cancel"];
	[alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response){
		if(response == NSAlertFirstButtonReturn)
			restart();
	}];
}

// ========
// = Menu =
// ========

- (void)addAgentItemsToMenu:(NSMenu*)menu action:(SEL)action
{
	[menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Your account"]];
	for(AgentPaneAgent* agent in AgentPaneAgent.terminalAgents)
	{
		BOOL available = [self isAvailable:agent];
		NSString* title = available || !_installed ? agent.title : [NSString stringWithFormat:@"%@ (not installed)", agent.title];
		NSMenuItem* item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
		item.target = self;
		item.representedObject = agent;
		item.enabled = available;
	}
	AgentPaneAgent* claudeChat = AgentPaneAgent.claudeACPAgent;
	BOOL claudeChatAvailable = [self isAvailable:claudeChat];
	NSMenuItem* claudeChatItem = [menu addItemWithTitle:claudeChatAvailable || !_installed ? claudeChat.title : @"Claude (chat) (not installed)" action:action keyEquivalent:@""];
	claudeChatItem.target = self;
	claudeChatItem.representedObject = claudeChat;
	claudeChatItem.enabled = claudeChatAvailable;
	claudeChatItem.toolTip = @"Claude through its ACP adapter, in TextMate's chat, signed in like Claude Code";

	AgentPaneAgent* antigravity = AgentPaneAgent.antigravityAgent;
	BOOL agyInstalled = [InstalledCommands() containsObject:@"agy"];
	NSMenuItem* agyItem = [menu addItemWithTitle:agyInstalled ? antigravity.title : @"Antigravity (not installed)" action:action keyEquivalent:@""];
	agyItem.target = self;
	agyItem.representedObject = antigravity;
	agyItem.enabled = agyInstalled;

	AgentPaneAgent* codex = AgentPaneAgent.codexAgent;
	BOOL codexAvailable = [self isAvailable:codex];
	NSMenuItem* codexItem = [menu addItemWithTitle:codexAvailable || !_installed ? codex.title : @"Codex (not installed)" action:action keyEquivalent:@""];
	codexItem.target = self;
	codexItem.representedObject = codex;
	codexItem.enabled = codexAvailable;
	codexItem.toolTip = @"Codex through its ACP adapter, signed in with codex login";

	[menu addItem:[NSMenuItem sectionHeaderWithTitle:@"In TextMate"]];
	AgentPaneAgent* anthropic = AgentPaneAgent.anthropicAgent;
	NSMenuItem* anthropicItem = [menu addItemWithTitle:anthropic.title action:action keyEquivalent:@""];
	anthropicItem.target = self;
	anthropicItem.representedObject = anthropic;
	anthropicItem.toolTip = @"Chat with Claude through the Anthropic API, billed to your API key";

	NSArray<AgentPaneAgent*>* custom = AgentPaneAgent.customAgents;
	[menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Custom"]];
	for(AgentPaneAgent* agent in custom)
	{
		NSMenuItem* item = [menu addItemWithTitle:agent.command.length ? agent.title : [agent.title stringByAppendingString:@" (no command)"] action:action keyEquivalent:@""];
		item.target = self;
		item.representedObject = agent;
		item.enabled = [self isAvailable:agent];
		item.toolTip = agent.command;
	}
	NSMenuItem* addItem = [menu addItemWithTitle:@"Add Agent\u2026" action:@selector(openSettings:) keyEquivalent:@""];
	addItem.target  = self;
	addItem.toolTip = @"Add an agent of your own in Settings → Agents";

	// Menu item images are not drawn by this macOS; the icon goes in the
	// title as an attachment instead.
	for(NSMenuItem* item in menu.itemArray)
	{
		if(![item.representedObject isKindOfClass:[AgentPaneAgent class]])
			continue;
		NSFont* font = [NSFont menuFontOfSize:0];
		NSTextAttachment* attachment = [NSTextAttachment new];
		attachment.image  = [(AgentPaneAgent*)item.representedObject iconOfSize:16];
		attachment.bounds = NSMakeRect(0, round((font.capHeight - 16) / 2), 16, 16);
		NSMutableAttributedString* title = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
		[title appendAttributedString:[[NSAttributedString alloc] initWithString:[@"  " stringByAppendingString:item.title] attributes:@{
			NSFontAttributeName: font,
			NSForegroundColorAttributeName: item.enabled ? NSColor.labelColor : NSColor.tertiaryLabelColor,
		}]];
		item.attributedTitle = title;
	}
}

// ==========
// = Views  =
// ==========

- (BOOL)focusIsInPane
{
	NSResponder* responder = self.view.window.firstResponder;
	return [responder isKindOfClass:[NSView class]] && [(NSView*)responder isDescendantOf:self.view];
}

// Every session view stays in the pane; only the selected tab's is visible.
// Removing a WKWebView from its window lets WebKit suspend it, which would
// stall a terminal agent working in a background tab.
- (void)showView:(NSView*)view
{
	if(view && view.superview != _body)
	{
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[_body addSubview:view];
		[NSLayoutConstraint activateConstraints:@[
			[view.leadingAnchor constraintEqualToAnchor:_body.leadingAnchor],
			[view.trailingAnchor constraintEqualToAnchor:_body.trailingAnchor],
			[view.topAnchor constraintEqualToAnchor:_body.topAnchor],
			[view.bottomAnchor constraintEqualToAnchor:_body.bottomAnchor],
		]];
	}

	NSMutableSet* tabViews = [NSMutableSet set];
	for(AgentPaneTab* tab in _tabs)
	{
		if(tab.view)
			[tabViews addObject:tab.view];
	}
	for(NSView* subview in [_body.subviews copy])
	{
		if(subview == view)
			subview.hidden = NO;
		else if([tabViews containsObject:subview])
			subview.hidden = YES;
		else
			[subview removeFromSuperview]; // the placeholder
	}
}

- (NSView*)placeholderView
{
	return [self messageViewWithText:@"No agent found. Install Claude Code, Gemini CLI or Codex from Settings → Agents, or open a tab with + and pick Claude (API key)." buttonTitle:@"Open Settings" action:@selector(openSettings:)];
}

- (NSView*)missingKeyView
{
	return [self messageViewWithText:@"Add your Anthropic API key in Settings → Agents to chat with Claude here. Usage is billed to that key.\n\nTo use your Claude subscription instead, pick Claude Code above." buttonTitle:@"Open Settings" action:@selector(openSettings:)];
}

- (NSView*)messageViewWithText:(NSString*)text buttonTitle:(NSString*)buttonTitle action:(SEL)action
{
	NSTextField* label = [NSTextField wrappingLabelWithString:text];
	label.alignment = NSTextAlignmentCenter;
	label.textColor = NSColor.secondaryLabelColor;

	NSMutableArray* views = [NSMutableArray arrayWithObject:label];
	if(buttonTitle)
		[views addObject:[NSButton buttonWithTitle:buttonTitle target:self action:action]];

	NSStackView* stack = [NSStackView stackViewWithViews:views];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.spacing     = 12;
	stack.translatesAutoresizingMaskIntoConstraints = NO;

	NSView* view = [NSView new];
	[view addSubview:stack];
	[NSLayoutConstraint activateConstraints:@[
		[stack.centerYAnchor constraintEqualToAnchor:view.centerYAnchor],
		[stack.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:24],
		[stack.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-24],
		[label.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
	]];
	return view;
}

- (void)openSettings:(id)sender
{
	[NSApp sendAction:NSSelectorFromString(@"showPreferences:") to:nil from:self];
}

// The API key or ACP command may have changed in Settings meanwhile.
- (void)viewDidAppear
{
	[super viewDidAppear];
	if(!_installed)
		return;
	if(!_tabs.count) // the last tab was closed, which hid the pane
	{
		if(AgentPaneAgent* agent = [self defaultAgent])
		{
			_wantsFocus = YES;
			[self addTabForAgent:agent select:YES];
		}
		[self sendPendingSelection];
		return;
	}
	if(AgentPaneTab* tab = _selectedTab; tab && (!tab.hasSession || tab.agent.isCustom))
	{
		_selectedTab = nil;
		[self selectTab:tab];
	}
}

- (void)sendSelection:(AgentSelection*)selection
{
	if(!selection.path)
		return NSBeep();
	if(!_installed || !_selectedTab)
	{
		_pendingSelection = selection; // the pane is still loading its tabs
		return;
	}

	NSInteger start = selection.isEmpty ? -1 : selection.startLine;
	NSString* mention = AgentMentionText(selection.path, _context.workspaceFolders, start, selection.endLine, selection.endCharacter);
	if(!_selectedTab.hasSession)
		[self selectTab:_selectedTab];

	if(_selectedTab.terminal)
		[_selectedTab.terminal pasteText:[mention stringByAppendingString:@" "]];
	else if(_selectedTab.chat)
		[_selectedTab.chat insertReference:[mention stringByAppendingString:@" "]];
	else
		return NSBeep(); // e.g. Claude (API key) without a key
	[self focusAgent];
}

- (void)sendPendingSelection
{
	AgentSelection* selection = _pendingSelection;
	_pendingSelection = nil;
	if(selection)
		[self sendSelection:selection];
}

- (void)focusAgent
{
	_wantsFocus = YES;
	if(_selectedTab.terminal)
	{
		_wantsFocus = NO;
		[_selectedTab.terminal focus];
	}
	else if(_selectedTab.chat)
	{
		_wantsFocus = NO;
		[_selectedTab.chat focusInput];
	}
}

- (void)close:(id)sender
{
	if(self.closeHandler)
		self.closeHandler();
}

- (void)shutdown
{
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(applyCustomAgentChanges) object:nil];
	[NSNotificationCenter.defaultCenter removeObserver:self name:NSUserDefaultsDidChangeNotification object:nil];
	for(AgentPaneTab* tab in _tabs)
		[tab stop];
	[_tabs removeAllObjects];
	_selectedTab = nil;
}
@end
