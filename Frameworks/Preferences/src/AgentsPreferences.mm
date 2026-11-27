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

	NSGridView* gridView = [NSGridView gridViewWithViews:@[
		@[ OakCreateLabel(@"Claude Code:"), claudeCheckBox ],
		@[ NSGridCell.emptyContentView,     claudeHelp     ],
	]];

	self.view = OakSetupGridViewWithSeparators(gridView);

	[claudeCheckBox bind:NSValueBinding toObject:self withKeyPath:@"claudeIDEServerEnabled" options:nil];
}
@end
