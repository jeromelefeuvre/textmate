#import "AgentsPreferences.h"
#import "Keys.h"
#import <OakAppKit/OakUIConstructionFunctions.h>

@implementation AgentsPreferences
- (id)init
{
	NSImage* icon = [NSImage imageWithSystemSymbolName:@"sparkles" accessibilityDescription:@"Agents"];
	if(self = [super initWithNibName:nil label:@"Agents" image:icon])
	{
		self.defaultsProperties = @{
			@"claudeIDEServerEnabled": kUserDefaultsClaudeIDEServerEnabledKey,
			@"agentCommand":           kUserDefaultsAgentCommandKey,
		};
	}
	return self;
}

- (void)loadView
{
	NSButton* claudeCheckBox = OakCreateCheckBox(@"Let Claude Code connect to TextMate");
	NSTextField* claudeHelp  = [NSTextField wrappingLabelWithString:@"Run claude in a terminal from a folder open in TextMate, then type /ide. Claude sees the current selection and asks for approval of its edits in a diff window."];
	claudeHelp.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	claudeHelp.textColor = NSColor.secondaryLabelColor;
	[claudeHelp.widthAnchor constraintEqualToConstant:380].active = YES;

	NSTextField* commandField = [NSTextField textFieldWithString:@""];
	commandField.placeholderString = @"Command that starts an ACP agent";
	commandField.font = [NSFont monospacedSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
	[commandField.widthAnchor constraintEqualToConstant:380].active = YES;
	NSTextField* commandHelp = [NSTextField wrappingLabelWithString:@"Any agent speaking the Agent Client Protocol over stdio (Gemini CLI, Codex, Claude Code through an ACP adapter, …). It runs in the project folder through your login shell. Open it with Window → Agent Chat."];
	commandHelp.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
	commandHelp.textColor = NSColor.secondaryLabelColor;
	[commandHelp.widthAnchor constraintEqualToConstant:380].active = YES;

	NSGridView* gridView = [NSGridView gridViewWithViews:@[
		@[ OakCreateLabel(@"Claude Code:"),    claudeCheckBox ],
		@[ NSGridCell.emptyContentView,        claudeHelp     ],
		@[ ],
		@[ OakCreateLabel(@"ACP agent:"),      commandField   ],
		@[ NSGridCell.emptyContentView,        commandHelp    ],
	]];

	self.view = OakSetupGridViewWithSeparators(gridView, { 2 });
	[commandField bind:NSValueBinding toObject:self withKeyPath:@"agentCommand" options:@{ NSContinuouslyUpdatesValueBindingOption: @YES }];

	[claudeCheckBox bind:NSValueBinding toObject:self withKeyPath:@"claudeIDEServerEnabled" options:nil];
}
@end
