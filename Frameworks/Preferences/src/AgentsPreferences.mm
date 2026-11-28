#import "AgentsPreferences.h"
#import "Keys.h"
#import "AgentKeychain.h"
#import <OakAppKit/OakUIConstructionFunctions.h>

static NSTextField* HelpLabel (NSString* text)
{
	NSTextField* label = [NSTextField wrappingLabelWithString:text];
	label.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	label.textColor = NSColor.secondaryLabelColor;
	[label.widthAnchor constraintEqualToConstant:380].active = YES;
	return label;
}

@interface AgentsPreferences ()
{
	NSSecureTextField* _apiKeyField;
	NSButton* _removeKeyButton;
}
@end

@implementation AgentsPreferences
- (id)init
{
	NSImage* icon = [NSImage imageWithSystemSymbolName:@"sparkles" accessibilityDescription:@"Agents"];
	if(self = [super initWithNibName:nil label:@"Agents" image:icon])
	{
		self.defaultsProperties = @{
			@"claudeIDEServerEnabled": kUserDefaultsClaudeIDEServerEnabledKey,
			@"agentCommand":           kUserDefaultsAgentCommandKey,
			@"anthropicModel":         kUserDefaultsAnthropicModelKey,
		};
	}
	return self;
}

- (void)loadView
{
	NSButton* claudeCheckBox = OakCreateCheckBox(@"Let Claude Code connect to TextMate");
	NSTextField* claudeHelp  = HelpLabel(@"Run claude in a terminal from a folder open in TextMate, then type /ide. Claude sees the current selection and asks for approval of its edits in a diff window.");

	NSTextField* paneHelp = HelpLabel(@"Window → Show Agent Pane (⌃⌘A) opens the agent pane, where you pick the agent. Claude Code, Gemini CLI and Codex run there with your own account. The settings below are for the agents TextMate runs itself.");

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

	NSGridView* gridView = [NSGridView gridViewWithViews:@[
		@[ OakCreateLabel(@"Claude Code:"),     claudeCheckBox ],
		@[ NSGridCell.emptyContentView,         claudeHelp     ],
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

	self.view = OakSetupGridViewWithSeparators(gridView, { 2, 4, 8 });

	[claudeCheckBox bind:NSValueBinding toObject:self withKeyPath:@"claudeIDEServerEnabled" options:nil];
	[modelComboBox bind:NSValueBinding toObject:self withKeyPath:@"anthropicModel" options:nil];
	[commandField bind:NSValueBinding toObject:self withKeyPath:@"agentCommand" options:@{ NSContinuouslyUpdatesValueBindingOption: @YES }];

	[self updateAPIKeyState];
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
