#import "AgentsPreferences.h"
#import "Keys.h"
#import "AgentKeychain.h"
#import "AgentInstallations.h"
#import <OakAppKit/OakUIConstructionFunctions.h>

static NSTextField* HelpLabel (NSString* text)
{
	NSTextField* label = [NSTextField wrappingLabelWithString:text];
	label.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	label.textColor = NSColor.secondaryLabelColor;
	[label.widthAnchor constraintEqualToConstant:380].active = YES;
	return label;
}

// One command-line agent in Settings: whether it is installed, the command
// that installs it, and a button that runs that command.
@interface AgentInstallRow : NSObject
@property (nonatomic) AgentInstallation* agent;
@property (nonatomic) NSImageView* statusIcon;
@property (nonatomic) NSTextField* statusLabel;
@property (nonatomic) NSButton* installButton;
@property (nonatomic) NSProgressIndicator* spinner;
@property (nonatomic) NSTextField* commandLabel;
@property (nonatomic) BOOL installing;
@end

@implementation AgentInstallRow
@end

@interface AgentsPreferences ()
{
	NSSecureTextField* _apiKeyField;
	NSButton* _removeKeyButton;
	NSArray<AgentInstallRow*>* _installRows;
	NSTextField* _nodeHint;
	NSGridRow* _nodeHintRow;
	NSButton* _checkAgainButton;
}
@end

// Top-down coordinates, so the pane starts scrolled to its first row.
@interface AgentsPreferencesDocumentView : NSView
@end

@implementation AgentsPreferencesDocumentView
- (BOOL)isFlipped { return YES; }
@end

@implementation AgentsPreferences
- (id)init
{
	NSImage* icon = [NSImage imageWithSystemSymbolName:@"sparkles" accessibilityDescription:@"Agents"];
	if(self = [super initWithNibName:nil label:@"Agents" image:icon])
	{
		self.defaultsProperties = @{
			@"claudeIDEServerEnabled": kUserDefaultsClaudeIDEServerEnabledKey,
			@"geminiIDEServerEnabled": kUserDefaultsGeminiIDEServerEnabledKey,
			@"agentCommand":           kUserDefaultsAgentCommandKey,
			@"anthropicModel":         kUserDefaultsAnthropicModelKey,
		};
	}
	return self;
}

- (void)loadView
{
	NSButton* claudeCheckBox = OakCreateCheckBox(@"Let Claude Code connect to TextMate");
	NSTextField* claudeHelp  = HelpLabel(@"Claude Code sees the current selection and asks for approval of its edits in a diff window, in the agent pane or in a terminal (type /ide there).");
	NSButton* geminiCheckBox = OakCreateCheckBox(@"Let Gemini CLI connect to TextMate");
	NSTextField* geminiHelp  = HelpLabel(@"Gemini CLI sees the current selection and shows its edits in a diff window. In the agent pane it connects on its own; the first time, it may ask to enable IDE integration (/ide enable). Gemini CLI needs a Google AI Pro or Ultra subscription, a Gemini API key or Vertex AI: free Google accounts were moved to Antigravity.");

	NSTextField* paneHelp = HelpLabel(@"The settings below are for the agents TextMate runs itself, picked under “In TextMate” in the agent pane.");

	_apiKeyField = [NSSecureTextField new];
	_apiKeyField.target = self;
	_apiKeyField.action = @selector(takeAPIKeyFrom:);
	_apiKeyField.cell.sendsActionOnEndEditing = YES;
	[_apiKeyField.widthAnchor constraintEqualToConstant:280].active = YES;
	_removeKeyButton = OakCreateButton(@"Remove");
	_removeKeyButton.target = self;
	_removeKeyButton.action = @selector(removeAPIKey:);
	NSStackView* apiKeyRow = [NSStackView stackViewWithViews:@[ _apiKeyField, _removeKeyButton ]];
	NSTextField* apiKeyHelp = HelpLabel(@"For “Claude (API key)” in the agent pane. Stored in your login keychain; requests are billed to the key's organization. Create one at console.anthropic.com.");

	NSComboBox* modelComboBox = OakCreateComboBox();
	[modelComboBox addItemsWithObjectValues:@[ @"claude-opus-5-5", @"claude-sonnet-5-5", @"claude-haiku-5-5", @"claude-fable-5-2" ]];
	[modelComboBox.widthAnchor constraintEqualToConstant:280].active = YES;

	NSTextField* commandField = [NSTextField textFieldWithString:@""];
	commandField.placeholderString = @"Command that starts an ACP agent";
	commandField.font = [NSFont monospacedSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
	[commandField.widthAnchor constraintEqualToConstant:380].active = YES;
	NSTextField* commandHelp = HelpLabel(@"Any agent speaking the Agent Client Protocol over stdio. It runs in the project folder through your login shell and appears in the agent pane's picker.");

	NSMutableArray* installRows = [NSMutableArray array];
	NSMutableArray* agentGridRows = [NSMutableArray array];
	for(AgentInstallation* agent in AgentInstallations.agents)
	{
		AgentInstallRow* row = [AgentInstallRow new];
		row.agent = agent;
		row.statusIcon  = [NSImageView new];
		row.statusLabel = [NSTextField labelWithString:@"Checking…"];
		row.statusLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
		[row.statusLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
		row.installButton = OakCreateButton(@"Install");
		row.installButton.target = self;
		row.installButton.action = @selector(installAgent:);
		row.spinner = [NSProgressIndicator new];
		row.spinner.style = NSProgressIndicatorStyleSpinning;
		row.spinner.controlSize = NSControlSizeSmall;
		row.spinner.displayedWhenStopped = NO;

		row.commandLabel = [NSTextField labelWithString:agent.installCommand ?: @"Installed with Antigravity — antigravity.google"];
		row.commandLabel.font       = [NSFont monospacedSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
		row.commandLabel.textColor  = NSColor.secondaryLabelColor;
		row.commandLabel.selectable = YES;
		row.commandLabel.toolTip    = agent.installCommand ? @"The command Install runs in your login shell; you can also paste it in a terminal" : @"Install Antigravity from antigravity.google";

		NSStackView* statusRow = [NSStackView stackViewWithViews:@[ row.statusIcon, row.statusLabel, row.spinner, row.installButton ]];
		[statusRow.widthAnchor constraintEqualToConstant:380].active = YES;
		[row.statusLabel setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

		[agentGridRows addObject:@[ OakCreateLabel([agent.title stringByAppendingString:@":"]), statusRow ]];
		[agentGridRows addObject:@[ NSGridCell.emptyContentView, row.commandLabel ]];
		[installRows addObject:row];
	}
	_installRows = installRows;

	_nodeHint = HelpLabel(@"Gemini CLI and Codex install with npm, which comes with Node.js; Codex also runs in the agent pane through npx. Install Node.js first, for example with Homebrew: brew install node");
	_checkAgainButton = OakCreateButton(@"Check Again");
	_checkAgainButton.target = self;
	_checkAgainButton.action = @selector(checkAgain:);
	NSTextField* agentsHelp = HelpLabel(@"These agents run in the agent pane (Window → Show Agent Pane, ⌃⌘A) with your own account: each one asks you to sign in the first time.");
	[agentGridRows addObject:@[ NSGridCell.emptyContentView, agentsHelp ]];
	[agentGridRows addObject:@[ NSGridCell.emptyContentView, _nodeHint ]];
	[agentGridRows addObject:@[ NSGridCell.emptyContentView, _checkAgainButton ]];

	NSMutableArray* gridRows = [NSMutableArray arrayWithArray:agentGridRows];
	[gridRows addObjectsFromArray:@[
		@[ ],
		@[ OakCreateLabel(@"Claude Code:"),     claudeCheckBox ],
		@[ NSGridCell.emptyContentView,         claudeHelp     ],
		@[ OakCreateLabel(@"Gemini CLI:"),      geminiCheckBox ],
		@[ NSGridCell.emptyContentView,         geminiHelp     ],
		@[ ],
		@[ OakCreateLabel(@"Agent pane:"),      paneHelp       ],
		@[ ],
		@[ OakCreateLabel(@"Claude API key:"),  apiKeyRow      ],
		@[ NSGridCell.emptyContentView,         apiKeyHelp     ],
		@[ OakCreateLabel(@"Model:"),           modelComboBox  ],
		@[ ],
		@[ OakCreateLabel(@"ACP agent:"),       commandField   ],
		@[ NSGridCell.emptyContentView,         commandHelp    ],
	]];
	NSGridView* gridView = [NSGridView gridViewWithViews:gridRows];

	NSUInteger first = agentGridRows.count;
	NSView* content = OakSetupGridViewWithSeparators(gridView, { first, first + 5, first + 7, first + 11 });
	_nodeHintRow = [gridView cellForView:_nodeHint].row; // hidden rows take no space, hidden views do
	self.view = [self scrollingViewWithContent:content];

	[claudeCheckBox bind:NSValueBinding toObject:self withKeyPath:@"claudeIDEServerEnabled" options:nil];
	[geminiCheckBox bind:NSValueBinding toObject:self withKeyPath:@"geminiIDEServerEnabled" options:nil];
	[modelComboBox bind:NSValueBinding toObject:self withKeyPath:@"anthropicModel" options:nil];
	[commandField bind:NSValueBinding toObject:self withKeyPath:@"agentCommand" options:@{ NSContinuouslyUpdatesValueBindingOption: @YES }];

	[self updateAPIKeyState];
	[self updateInstallRows];
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(installationsDidChange:) name:AgentInstallationsDidChangeNotification object:nil];
	[AgentInstallations checkWithCompletion:^{ [self updateInstallRows]; }];
}

// The pane is taller than many screens: it scrolls, and the window can be
// resized to show more of it.
- (NSView*)scrollingViewWithContent:(NSView*)content
{
	NSSize fitting = content.fittingSize;

	NSView* document = [AgentsPreferencesDocumentView new];
	document.translatesAutoresizingMaskIntoConstraints = NO;
	content.translatesAutoresizingMaskIntoConstraints = NO;
	[document addSubview:content];

	NSScrollView* scrollView = [NSScrollView new];
	scrollView.hasVerticalScroller   = YES;
	scrollView.hasHorizontalScroller = NO;
	scrollView.autohidesScrollers    = YES;
	scrollView.drawsBackground       = NO;
	scrollView.borderType            = NSNoBorder;
	scrollView.documentView          = document;
	scrollView.translatesAutoresizingMaskIntoConstraints = NO;

	NSRect screen = (NSScreen.mainScreen ?: NSScreen.screens.firstObject).visibleFrame;
	CGFloat height = MIN(fitting.height, MAX(320, NSHeight(screen) - 200));
	NSView* view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, fitting.width, height)];
	[view addSubview:scrollView];

	[NSLayoutConstraint activateConstraints:@[
		[scrollView.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
		[scrollView.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
		[scrollView.topAnchor constraintEqualToAnchor:view.topAnchor],
		[scrollView.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],

		[content.leadingAnchor constraintEqualToAnchor:document.leadingAnchor],
		[content.trailingAnchor constraintEqualToAnchor:document.trailingAnchor],
		[content.topAnchor constraintEqualToAnchor:document.topAnchor],
		[content.bottomAnchor constraintEqualToAnchor:document.bottomAnchor],
		[document.widthAnchor constraintEqualToAnchor:scrollView.contentView.widthAnchor],

		[view.widthAnchor constraintGreaterThanOrEqualToConstant:fitting.width],
		[view.heightAnchor constraintGreaterThanOrEqualToConstant:MIN(fitting.height, 320)],
	]];
	return view;
}

- (BOOL)isResizable
{
	return YES; // taller than many screens: it scrolls and the window can grow
}

- (void)dealloc
{
	[NSNotificationCenter.defaultCenter removeObserver:self];
}

// ===========================
// = Command-line agents     =
// ===========================

- (void)installationsDidChange:(NSNotification*)aNotification
{
	[self updateInstallRows];
}

- (void)updateInstallRows
{
	BOOL checked = AgentInstallations.hasChecked;
	BOOL busy = NO;
	for(AgentInstallRow* row in _installRows)
	{
		AgentInstallation* agent = row.agent;
		BOOL needsNode = agent.requiresNode && checked && !AgentInstallations.nodeInstalled;
		busy = busy || row.installing;

		NSString* symbol;
		NSColor* color;
		if(row.installing)
		{
			row.statusLabel.stringValue = agent.isInstalled ? @"Updating…" : @"Installing…";
			symbol = nil;
		}
		else if(!checked)
		{
			row.statusLabel.stringValue = @"Checking…";
			symbol = nil;
		}
		else if(agent.isInstalled)
		{
			row.statusLabel.stringValue = agent.version ? [NSString stringWithFormat:@"Installed — %@", agent.version] : @"Installed";
			row.statusLabel.toolTip     = agent.path;
			symbol = @"checkmark.circle.fill";
			color  = NSColor.systemGreenColor;
		}
		else
		{
			row.statusLabel.stringValue = needsNode ? @"Not installed — needs Node.js" : @"Not installed";
			row.statusLabel.toolTip     = nil;
			symbol = @"xmark.circle.fill";
			color  = NSColor.systemRedColor;
		}

		row.statusIcon.image = symbol ? [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:row.statusLabel.stringValue] : nil;
		row.statusIcon.contentTintColor = color;
		row.statusIcon.hidden = symbol == nil;
		row.installButton.title   = agent.isInstalled ? @"Update" : @"Install";
		row.installButton.enabled = checked && !row.installing && !needsNode && agent.installCommand != nil;
		row.installButton.hidden  = row.installing || agent.installCommand == nil;
		row.commandLabel.hidden = agent.installCommand != nil;
		if(row.installing || !checked)
			[row.spinner startAnimation:self];
		else
			[row.spinner stopAnimation:self];
	}

	BOOL nodeMissing = checked && !AgentInstallations.nodeInstalled;
	_nodeHint.hidden = !nodeMissing;
	_nodeHintRow.hidden = !nodeMissing;
	_checkAgainButton.enabled = checked && !busy;
}

- (void)checkAgain:(id)sender
{
	[AgentInstallations refresh];
	for(AgentInstallRow* row in _installRows)
		[row.spinner startAnimation:self];
	_checkAgainButton.enabled = NO;
}

- (void)installAgent:(NSButton*)sender
{
	AgentInstallRow* row = nil;
	for(AgentInstallRow* candidate in _installRows)
	{
		if(candidate.installButton == sender)
			row = candidate;
	}
	if(!row || row.installing)
		return;

	row.installing = YES;
	[self updateInstallRows];
	[AgentInstallations install:row.agent completion:^(BOOL success, NSString* output){
		row.installing = NO;
		[self updateInstallRows];
		if(success)
			return;

		NSString* tail = [output stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
		if(tail.length > 1500)
			tail = [@"…" stringByAppendingString:[tail substringFromIndex:tail.length - 1500]];

		NSAlert* alert = [NSAlert new];
		alert.alertStyle      = NSAlertStyleWarning;
		alert.messageText     = [NSString stringWithFormat:@"Installing %@ failed", row.agent.title];
		alert.informativeText = [NSString stringWithFormat:@"TextMate ran:\n%@\n\n%@", row.agent.installCommand, tail.length ? tail : @"(no output)"];
		[alert addButtonWithTitle:@"OK"];
		[alert addButtonWithTitle:@"Copy Command"];
		[alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response){
			if(response == NSAlertSecondButtonReturn)
			{
				[NSPasteboard.generalPasteboard clearContents];
				[NSPasteboard.generalPasteboard setString:row.agent.installCommand forType:NSPasteboardTypeString];
			}
		}];
	}];
}

// The stored key is never read back into the field: the placeholder only
// tells whether there is one. Committing an empty field changes nothing.
- (void)updateAPIKeyState
{
	BOOL hasKey = AgentKeychainAnthropicAPIKey() != nil;
	_apiKeyField.stringValue       = @"";
	_apiKeyField.placeholderString = hasKey ? @"Saved in keychain — type to replace" : @"sk-ant-…";
	_removeKeyButton.enabled       = hasKey;
}

- (void)takeAPIKeyFrom:(NSTextField*)sender
{
	NSString* apiKey = [sender.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	if(apiKey.length)
		AgentKeychainSetAnthropicAPIKey(apiKey);
	[self updateAPIKeyState];
}

- (void)removeAPIKey:(id)sender
{
	AgentKeychainSetAnthropicAPIKey(nil);
	[self updateAPIKeyState];
}
@end
